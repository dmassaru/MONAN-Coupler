!> @file mpas_grid_exchange.F90
!! @brief Troca de campos entre as células MPAS e a grade regular do cap.
!!
!! As células e a grade do cap (ATM@atm_cap) têm decomposições
!! independentes: quase toda célula está numa caixa de outro PET. Os campos
!! passam por isso pelo PET 0:
!!   cells_to_grid  das células à grade: soma local por caixa, reunião das
!!                  somas, média e preenchimento das caixas sem célula no
!!                  PET 0, entrega a cada PET da sua porção da grade;
!!   grid_to_cells  da grade às células: reunião das porções no PET 0 e
!!                  entrega a cada PET do valor da caixa de cada célula.
!!
!! Tudo o que só depende da posição das células é calculado uma vez, em
!! exchange_plan_create: a caixa de cada célula, os pontos que cada PET envia e
!! recebe, e as caixas de origem do preenchimento. Os campos de uma troca vão
!! todos na mesma mensagem. O volume que passa pelo PET 0 não cresce com o
!! número de PETs.
!!
!! O plano vale enquanto as células não mudarem de PET, o que o MONAN-A não
!! faz durante a rodada. O acesso ao ESMF_State fica no adaptador
!! (mpas_adapter.F90), e o cálculo puro, em mpas_cell_binning e
!! mpas_nearest_fill.
!!
!! INPE / CGCT / DIMNT, GT Acoplamento de Modelos.

module mpas_grid_exchange_mod

  use ESMF,                  only : ESMF_KIND_R8
  use mpi
  use mpas_cell_binning_mod, only : cell_boxes_east0, cell_boxes_west180, sum_cells_by_slot, &
                                    mean_by_box, fill_empty_bins
  use mpas_nearest_fill_mod, only : nearest_map_t, nearest_map, fill_from_map
  implicit none
  private

  public :: exchange_plan_t, exchange_plan_create, cells_to_grid, grid_to_cells

  integer, parameter :: R8 = ESMF_KIND_R8

  !> Maior número de longitudes em que as caixas vazias são preenchidas por
  !! passadas (fill_empty_bins): a grade de 1 grau, cujos resultados estão
  !! nas linhas de base. Grades mais finas usam a caixa com célula mais
  !! próxima (mpas_nearest_fill).
  integer, parameter :: ITERATIVE_FILL_MAX_NX = 360

  !> Máximo de passadas de fill_empty_bins.
  integer, parameter :: N_FILL_ITER = 12

  !> Pontos da grade que cada PET envia ao PET 0 ou recebe dele.
  type :: point_list_t
    integer, allocatable :: local(:)     !< pontos deste PET
    integer, allocatable :: all(:)       !< os de todos, em ordem de PET (só no PET 0)
    integer, allocatable :: counts(:)    !< pontos por PET
    integer, allocatable :: offsets(:)   !< posição, em all, antes do 1º de cada PET
  end type point_list_t

  !> O que não muda entre trocas. Pontos por posição na grade, column-major.
  type :: exchange_plan_t
    integer :: comm = MPI_COMM_NULL        !< comunicador do componente
    integer :: rank = -1                   !< PET no comunicador
    integer :: nx = 0                      !< pontos em longitude
    integer :: ny = 0                      !< pontos em latitude
    integer :: n_cells = 0                 !< células deste PET
    integer, allocatable :: cell_slot(:)   !< posição, em boxes%local, da caixa da célula
    type(point_list_t) :: boxes            !< caixas com célula; longitude a partir de 0°
    type(point_list_t) :: tile_east0       !< porção local da grade; a partir de 0°
    type(point_list_t) :: tile_west180     !< porção local da grade; a partir de -180°
    type(point_list_t) :: cells            !< caixa de cada célula; a partir de -180°
    integer, allocatable :: cell_count(:)  !< células por caixa (só no PET 0)
    type(nearest_map_t) :: nearest         !< preenchimento das grades finas (PET 0)
    integer :: n_fill_iter = 0             !< passadas do preenchimento (0 nas grades finas)
    integer :: n_holes_pre = 0             !< caixas sem célula (PET 0)
    integer :: n_holes_post = 0            !< as que o preenchimento não alcança (PET 0)
  end type exchange_plan_t

contains

  !> @brief Calcula o plano da troca. Coletiva em comm.
  !!
  !! comm é o comunicador do componente, e não MPI_COMM_WORLD: no modo
  !! concorrente o oceano não executa este código, e a coletiva travaria.
  !!
  !! @param[out] plan              plano
  !! @param[in]  comm              comunicador do componente
  !! @param[in]  nx, ny            tamanho da grade, nx par
  !! @param[in]  lon_rad, lat_rad  centros das células próprias do PET [rad]
  !! @param[in]  lower, upper      limites (i, j) da porção local da grade
  subroutine exchange_plan_create(plan, comm, nx, ny, lon_rad, lat_rad, lower, upper)
    type(exchange_plan_t), intent(out) :: plan
    integer,  intent(in) :: comm, nx, ny
    real(R8), intent(in) :: lon_rad(:), lat_rad(:)
    integer,  intent(in) :: lower(2), upper(2)
    integer :: i, ierr, j

    plan%comm = comm
    plan%nx = nx
    plan%ny = ny
    plan%n_cells = size(lon_rad)
    call MPI_Comm_rank(comm, plan%rank, ierr)

    call plan_boxes(plan, cell_boxes_east0(lon_rad, lat_rad, nx, ny))
    if (plan%rank == 0) call plan_fill(plan)

    ! O centro da coluna i, a partir de -180°, está na coluna i + nx/2 a
    ! partir de 0°, com volta na costura.
    plan%tile_west180%local = [(((j - 1)*nx + i, i = lower(1), upper(1)), j = lower(2), upper(2))]
    plan%tile_east0%local = [(((j - 1)*nx + modulo(i - 1 + nx/2, nx) + 1, &
                               i = lower(1), upper(1)), j = lower(2), upper(2))]
    plan%cells%local = cell_boxes_west180(lon_rad, lat_rad, nx, ny)
    call gather_points(plan%tile_west180, comm)
    call gather_points(plan%tile_east0, comm)
    call gather_points(plan%cells, comm)
  end subroutine exchange_plan_create

  !> @brief Caixas com célula deste PET e contagem de células de todos.
  !!
  !! @param[inout] plan  plano
  !! @param[in]    box   caixa de cada célula
  subroutine plan_boxes(plan, box)
    type(exchange_plan_t), intent(inout) :: plan
    integer, intent(in) :: box(:)
    integer, allocatable :: local_count(:), slot_of_box(:)
    integer :: ierr, k, n_boxes

    n_boxes = plan%nx * plan%ny
    allocate(local_count(n_boxes), slot_of_box(n_boxes))
    local_count = 0
    do k = 1, size(box)
      local_count(box(k)) = local_count(box(k)) + 1
    end do
    plan%boxes%local = pack([(k, k = 1, n_boxes)], local_count > 0)
    slot_of_box = 0
    slot_of_box(plan%boxes%local) = [(k, k = 1, size(plan%boxes%local))]
    plan%cell_slot = slot_of_box(box)
    call gather_points(plan%boxes, plan%comm)

    allocate(plan%cell_count(merge(n_boxes, 0, plan%rank == 0)))
    call MPI_Reduce(local_count, plan%cell_count, n_boxes, MPI_INTEGER, MPI_SUM, 0, plan%comm, ierr)
  end subroutine plan_boxes

  !> @brief Prepara o preenchimento das caixas sem célula, no PET 0.
  !! @param[inout] plan  plano, com cell_count pronto
  subroutine plan_fill(plan)
    type(exchange_plan_t), intent(inout) :: plan
    real(R8), allocatable :: no_values(:,:), counts(:,:)

    plan%n_holes_pre = count(plan%cell_count == 0)
    if (plan%nx > ITERATIVE_FILL_MAX_NX) then
      plan%nearest = nearest_map(reshape(plan%cell_count > 0, [plan%nx, plan%ny]))
      plan%n_holes_post = plan%n_holes_pre - size(plan%nearest%hole)
    else
      plan%n_fill_iter = N_FILL_ITER
      allocate(no_values(plan%nx, plan%ny), source=0.0_R8)
      counts = reshape(real(plan%cell_count, R8), [plan%nx, plan%ny])
      call fill_empty_bins(plan%n_fill_iter, no_values, counts, plan%n_holes_pre, plan%n_holes_post)
    end if
  end subroutine plan_fill

  !> @brief Reúne no PET 0 a lista de pontos de cada PET, a partir de local.
  !! @param[inout] points  lista
  !! @param[in]    comm    comunicador do componente
  subroutine gather_points(points, comm)
    type(point_list_t), intent(inout) :: points
    integer, intent(in) :: comm
    integer :: ierr, ipet, n_pets, rank

    call MPI_Comm_size(comm, n_pets, ierr)
    call MPI_Comm_rank(comm, rank, ierr)
    allocate(points%counts(n_pets), points%offsets(n_pets))
    call MPI_Allgather(size(points%local), 1, MPI_INTEGER, points%counts, 1, MPI_INTEGER, comm, ierr)
    points%offsets(1) = 0
    do ipet = 2, n_pets
      points%offsets(ipet) = points%offsets(ipet - 1) + points%counts(ipet - 1)
    end do
    allocate(points%all(merge(sum(points%counts), 0, rank == 0)))
    call MPI_Gatherv(points%local, size(points%local), MPI_INTEGER, points%all, points%counts, &
                     points%offsets, MPI_INTEGER, 0, comm, ierr)
  end subroutine gather_points

  !> @brief Leva os campos das células à porção local da grade. Coletiva.
  !!
  !! @param[in]  plan    plano
  !! @param[in]  values  valores (célula, campo)
  !! @param[out] tile    valores (ponto local em column-major, campo)
  subroutine cells_to_grid(plan, values, tile)
    type(exchange_plan_t), intent(in) :: plan
    real(R8), intent(in)  :: values(:,:)
    real(R8), intent(out) :: tile(:,:)
    real(R8), allocatable :: grid(:,:), sums(:,:), sums_all(:,:)
    integer :: n_fields

    n_fields = size(values, 2)
    allocate(sums(n_fields, size(plan%boxes%local)))
    call sum_cells_by_slot(plan%cell_slot, values, sums)
    call gather_values(plan%boxes, plan%comm, sums, sums_all)

    allocate(grid(n_fields, size(plan%cell_count)))
    if (plan%rank == 0) then
      call mean_by_box(plan%boxes%all, sums_all, plan%cell_count, grid)
      call fill_holes(plan, grid)
    end if
    call scatter_values(plan%tile_east0, plan%comm, grid, tile)
  end subroutine cells_to_grid

  !> @brief Preenche as caixas sem célula, pelo método da resolução da grade.
  !!
  !! @param[in]    plan  plano
  !! @param[inout] grid  valores (campo, caixa)
  subroutine fill_holes(plan, grid)
    type(exchange_plan_t), intent(in) :: plan
    real(R8), intent(inout) :: grid(:,:)
    real(R8), allocatable :: counts(:,:), values(:,:)
    integer :: f, n_post, n_pre

    if (plan%nx > ITERATIVE_FILL_MAX_NX) then
      call fill_from_map(plan%nearest, grid)
      return
    end if
    do f = 1, size(grid, 1)
      values = reshape(grid(f, :), [plan%nx, plan%ny])
      counts = reshape(real(plan%cell_count, R8), [plan%nx, plan%ny])
      call fill_empty_bins(plan%n_fill_iter, values, counts, n_pre, n_post)
      grid(f, :) = reshape(values, [size(values)])
    end do
  end subroutine fill_holes

  !> @brief Leva os campos da porção local da grade às células, cada uma com o
  !! valor da caixa que a contém. Coletiva.
  !!
  !! @param[in]  plan    plano
  !! @param[in]  tile    valores (ponto local em column-major, campo)
  !! @param[out] values  valores (célula, campo)
  subroutine grid_to_cells(plan, tile, values)
    type(exchange_plan_t), intent(in) :: plan
    real(R8), intent(in)  :: tile(:,:)
    real(R8), intent(out) :: values(:,:)
    real(R8), allocatable :: grid(:,:), tile_by_point(:,:), tiles_all(:,:)

    tile_by_point = transpose(tile)
    call gather_values(plan%tile_west180, plan%comm, tile_by_point, tiles_all)
    allocate(grid(size(tile, 2), size(plan%cell_count)))
    if (plan%rank == 0) grid(:, plan%tile_west180%all) = tiles_all
    call scatter_values(plan%cells, plan%comm, grid, values)
  end subroutine grid_to_cells

  !> @brief Reúne no PET 0 os valores dos pontos de cada PET, em ordem de PET.
  !!
  !! @param[in]  points      pontos enviados
  !! @param[in]  comm        comunicador do componente
  !! @param[in]  values      valores deste PET (campo, ponto)
  !! @param[out] values_all  valores de todos (campo, ponto), só no PET 0
  subroutine gather_values(points, comm, values, values_all)
    type(point_list_t), intent(in) :: points
    integer,  intent(in) :: comm
    real(R8), contiguous, intent(in) :: values(:,:)
    real(R8), allocatable, intent(out) :: values_all(:,:)
    integer :: ierr, n_fields

    n_fields = size(values, 1)
    allocate(values_all(n_fields, size(points%all)))
    call MPI_Gatherv(values, size(values), MPI_DOUBLE_PRECISION, values_all, &
                     n_fields * points%counts, n_fields * points%offsets, MPI_DOUBLE_PRECISION, &
                     0, comm, ierr)
  end subroutine gather_values

  !> @brief Entrega a cada PET os valores dos seus pontos da grade.
  !!
  !! @param[in]  points  pontos recebidos
  !! @param[in]  comm    comunicador do componente
  !! @param[in]  grid    valores (campo, ponto da grade), usados só no PET 0
  !! @param[out] values  valores deste PET (ponto, campo)
  subroutine scatter_values(points, comm, grid, values)
    type(point_list_t), intent(in) :: points
    integer,  intent(in)  :: comm
    real(R8), intent(in)  :: grid(:,:)
    real(R8), intent(out) :: values(:,:)
    real(R8), allocatable :: received(:,:), sent(:,:)
    integer :: ierr, k, n_fields

    n_fields = size(grid, 1)
    allocate(sent(n_fields, size(points%all)), received(n_fields, size(points%local)))
    do k = 1, size(points%all)
      sent(:, k) = grid(:, points%all(k))
    end do
    call MPI_Scatterv(sent, n_fields * points%counts, n_fields * points%offsets, &
                      MPI_DOUBLE_PRECISION, received, size(received), MPI_DOUBLE_PRECISION, &
                      0, comm, ierr)
    values = transpose(received)
  end subroutine scatter_values

end module mpas_grid_exchange_mod
