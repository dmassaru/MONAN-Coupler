!> @file troca_agrupada.F90
!! @brief Protótipo da passagem de vários campos entre as células e a grade do cap.
!!
!! Serve só à medição de custo (mede_campo.F90): não faz parte do esmApp. Dá os
!! mesmos valores, bit a bit, que state_set_field_1d (ida) e
!! state_get_field_1d (volta), com três diferenças:
!!   - o que depende só da posição das células (caixa de cada célula, caixa
!!     com célula mais próxima de cada caixa vazia) é calculado uma vez, em
!!     exchange_plan_create;
!!   - todos os campos vão na mesma mensagem;
!!   - cada PET recebe só os pontos que usa, e não a grade inteira.
!! Supõe que as células não mudam de PET nem de lugar durante a rodada.
!!
!! INPE / CGCT / DIMNT, GT Acoplamento de Modelos.
module troca_agrupada_mod

  use ESMF,                  only : R8 => ESMF_KIND_R8
  use mpi
  use coupler_constants_mod, only : RAD2DEG, DEG2RAD
  use cpl_grids_mod,         only : index_trunc, lon_0to360_floor, lon_m180to180_floor, &
                                    center_lon_west180, center_lat_west180
  use mpas_cell_binning_mod, only : fill_empty_bins
  implicit none
  private

  public :: exchange_plan_t, exchange_plan_create, cells_to_grid, grid_to_cells

  !> Maior nx com preenchimento por passadas (o de mpas_cell_binning).
  integer, parameter :: ITERATIVE_FILL_MAX_NX = 360
  real(R8), parameter :: TIE_TOL = 1.0e-9_R8   !< a de mpas_nearest_fill
  integer,  parameter :: MAX_TIES = 64         !< caixas à mesma distância

  !> Pontos que cada PET troca com o PET 0: índice linear na grade, por PET.
  type :: point_list_t
    integer, allocatable :: local(:)      !< pontos deste PET
    integer, allocatable :: all(:)        !< pontos de todos, em ordem de PET (PET 0)
    integer, allocatable :: counts(:)     !< pontos por PET
    integer, allocatable :: offsets(:)    !< início de cada PET em all
  end type point_list_t

  !> O que não muda entre trocas.
  type :: exchange_plan_t
    integer :: comm = MPI_COMM_NULL
    integer :: rank = 0
    integer :: nx = 0
    integer :: ny = 0
    integer, allocatable :: cell_slot(:)   !< célula -> posição em boxes%local
    type(point_list_t)   :: boxes          !< caixas com célula, grade em [0, 360)
    type(point_list_t)   :: tile           !< porção local da grade, em [0, 360)
    type(point_list_t)   :: tile_west      !< a mesma, em [-180, 180)
    type(point_list_t)   :: cells          !< ponto lido por célula, em [-180, 180)
    real(R8), allocatable :: cell_count(:) !< células por caixa (PET 0)
    integer, allocatable :: hole(:)        !< caixas vazias (PET 0)
    integer, allocatable :: first(:)       !< início das origens de cada vazia
    integer, allocatable :: source(:)      !< caixas de origem
  end type exchange_plan_t

contains

  !> @brief Calcula o plano da troca.
  !!
  !! @param[out] plan              plano
  !! @param[in]  comm              comunicador do componente
  !! @param[in]  nx, ny            tamanho da grade
  !! @param[in]  lon_rad, lat_rad  centros das células deste PET [rad]
  !! @param[in]  lo, hi            limites da porção local da grade
  subroutine exchange_plan_create(plan, comm, nx, ny, lon_rad, lat_rad, lo, hi)
    type(exchange_plan_t), intent(out) :: plan
    integer, intent(in) :: comm, nx, ny, lo(2), hi(2)
    real(R8), intent(in) :: lon_rad(:), lat_rad(:)
    integer, allocatable :: box(:), slot(:), count_cells(:), all_counts(:)
    integer :: i, ierr, j, k

    plan%comm = comm
    plan%nx = nx
    plan%ny = ny
    call MPI_Comm_rank(comm, plan%rank, ierr)

    box = point_of(lon_0to360_floor(lon_rad * RAD2DEG), lat_rad * RAD2DEG, nx, ny)
    allocate(count_cells(nx*ny), source=0)
    do k = 1, size(box)
      count_cells(box(k)) = count_cells(box(k)) + 1
    end do
    plan%boxes%local = pack([(k, k = 1, nx*ny)], count_cells > 0)
    allocate(slot(nx*ny), source=0)
    slot(plan%boxes%local) = [(k, k = 1, size(plan%boxes%local))]
    plan%cell_slot = slot(box)
    call gather_points(plan%boxes, comm)

    allocate(all_counts(merge(nx*ny, 0, plan%rank == 0)))
    call MPI_Reduce(count_cells, all_counts, nx*ny, MPI_INTEGER, MPI_SUM, 0, comm, ierr)
    plan%cell_count = real(all_counts, R8)
    if (plan%rank == 0 .and. nx > ITERATIVE_FILL_MAX_NX) call find_sources(plan)

    allocate(plan%tile%local(0), plan%tile_west%local(0))
    plan%tile%local = [((point_of(east0(i), center_lat_west180(j, ny), nx, ny), &
                         i = lo(1), hi(1)), j = lo(2), hi(2))]
    plan%tile_west%local = [(((j - 1)*nx + i, i = lo(1), hi(1)), j = lo(2), hi(2))]
    plan%cells%local = point_of(lon_m180to180_floor(lon_rad * RAD2DEG) + 180.0_R8, &
                                lat_rad * RAD2DEG, nx, ny)
    call gather_points(plan%tile, comm)
    call gather_points(plan%tile_west, comm)
    call gather_points(plan%cells, comm)

  contains

    !> Centro da coluna i em [0, 360).
    pure real(R8) function east0(i)
      integer, intent(in) :: i
      east0 = center_lon_west180(i, nx)
      if (east0 < 0.0_R8) east0 = east0 + 360.0_R8
    end function east0

  end subroutine exchange_plan_create

  !> @brief Índice linear (column-major) da caixa que contém o ponto.
  elemental integer function point_of(lon, lat, nx, ny) result(point)
    real(R8), intent(in) :: lon, lat
    integer,  intent(in) :: nx, ny
    point = (index_trunc(lat + 90.0_R8, 180.0_R8/ny, ny) - 1)*nx + index_trunc(lon, 360.0_R8/nx, nx)
  end function point_of

  !> @brief Reúne no PET 0 a lista de pontos de cada PET.
  subroutine gather_points(points, comm)
    type(point_list_t), intent(inout) :: points
    integer, intent(in) :: comm
    integer :: ierr, k, n_pets

    call MPI_Comm_size(comm, n_pets, ierr)
    allocate(points%counts(n_pets), points%offsets(n_pets))
    call MPI_Allgather(size(points%local), 1, MPI_INTEGER, points%counts, 1, MPI_INTEGER, comm, ierr)
    points%offsets = [(sum(points%counts(1:k-1)), k = 1, n_pets)]
    allocate(points%all(sum(points%counts)))
    call MPI_Gatherv(points%local, size(points%local), MPI_INTEGER, points%all, points%counts, &
                     points%offsets, MPI_INTEGER, 0, comm, ierr)
  end subroutine gather_points

  !> @brief Caixas de origem de cada caixa vazia, na ordem de busca de
  !! nearest_value (mpas_nearest_fill): a ordem da soma decide o último bit.
  subroutine find_sources(plan)
    type(exchange_plan_t), intent(inout) :: plan
    real(R8), allocatable :: cos_lat(:), sin2_dlat(:), sin2_dlon(:)
    integer, allocatable :: work(:)
    integer :: found(MAX_TIES), h, k, n, used

    cos_lat   = [(cos(center_lat_west180(k, plan%ny)*DEG2RAD), k = 1, plan%ny)]
    sin2_dlat = [(sin(0.5_R8*k*(180.0_R8/plan%ny)*DEG2RAD)**2, k = 0, plan%ny - 1)]
    sin2_dlon = [(sin(0.5_R8*k*(360.0_R8/plan%nx)*DEG2RAD)**2, k = 0, plan%nx/2)]
    plan%hole = pack([(k, k = 1, plan%nx*plan%ny)], plan%cell_count < 0.5_R8)
    allocate(plan%first(size(plan%hole) + 1), work(8*size(plan%hole) + MAX_TIES))
    used = 0
    do h = 1, size(plan%hole)
      plan%first(h) = used + 1
      call search(mod(plan%hole(h) - 1, plan%nx) + 1, (plan%hole(h) - 1)/plan%nx + 1)
      if (used + n > size(work)) error stop 'troca_agrupada: muitas origens'
      work(used+1:used+n) = found(1:n)
      used = used + n
    end do
    plan%first(size(plan%hole) + 1) = used + 1
    plan%source = work(1:used)

  contains

    subroutine search(i, j)
      integer, intent(in) :: i, j
      real(R8) :: best, dist
      integer  :: di, j2, k2, side

      best = huge(1.0_R8)/2.0_R8
      n = 0
      do k2 = 0, plan%ny - 1
        if (sin2_dlat(k2+1) > best*(1.0_R8 + TIE_TOL)) exit
        do side = -1, merge(-1, 1, k2 == 0), 2
          j2 = j + side*k2
          if (j2 < 1 .or. j2 > plan%ny) cycle
          do di = 0, plan%nx/2
            dist = sin2_dlat(k2+1) + cos_lat(j)*cos_lat(j2)*sin2_dlon(di+1)
            if (dist > best*(1.0_R8 + TIE_TOL)) exit
            call consider((j2 - 1)*plan%nx + modulo(i - 1 + di, plan%nx) + 1, dist, best)
            if (di > 0 .and. 2*di < plan%nx) &
              call consider((j2 - 1)*plan%nx + modulo(i - 1 - di, plan%nx) + 1, dist, best)
          end do
        end do
      end do
    end subroutine search

    subroutine consider(box, dist, best)
      integer,  intent(in)    :: box
      real(R8), intent(in)    :: dist
      real(R8), intent(inout) :: best
      if (plan%cell_count(box) < 0.5_R8) return
      if (dist < best*(1.0_R8 - TIE_TOL)) then
        best = dist
        n = 0
      end if
      if (n == MAX_TIES) error stop 'troca_agrupada: muitos empates'
      n = n + 1
      found(n) = box
    end subroutine consider

  end subroutine find_sources

  !> @brief Ida: valores das células à porção local da grade, para todos os campos.
  !!
  !! @param[in]  plan        plano
  !! @param[in]  values      (célula, campo)
  !! @param[out] tile        (ponto local em column-major, campo)
  !! @param[out] root_stage  tempo do cálculo no PET 0 [s]
  subroutine cells_to_grid(plan, values, tile, root_stage)
    type(exchange_plan_t), intent(in) :: plan
    real(R8), intent(in)  :: values(:,:)
    real(R8), intent(out) :: tile(:,:)
    real(R8), intent(out) :: root_stage
    real(R8), allocatable :: sums(:,:), sums_all(:), grid(:,:), tiles_all(:)
    integer :: f, ierr, k, nf

    nf = size(values, 2)
    allocate(sums(nf, size(plan%boxes%local)), source=0.0_R8)
    do f = 1, nf
      do k = 1, size(values, 1)
        sums(f, plan%cell_slot(k)) = sums(f, plan%cell_slot(k)) + values(k, f)
      end do
    end do
    allocate(sums_all(nf*size(plan%boxes%all)))
    call MPI_Gatherv(sums, size(sums), MPI_DOUBLE_PRECISION, sums_all, nf*plan%boxes%counts, &
                     nf*plan%boxes%offsets, MPI_DOUBLE_PRECISION, 0, plan%comm, ierr)

    root_stage = MPI_Wtime()
    allocate(tiles_all(nf*size(plan%tile%all)))
    if (plan%rank == 0) then
      allocate(grid(nf, plan%nx*plan%ny), source=0.0_R8)
      do k = 1, size(plan%boxes%all)
        grid(:, plan%boxes%all(k)) = grid(:, plan%boxes%all(k)) + sums_all((k-1)*nf+1:k*nf)
      end do
      do k = 1, size(grid, 2)
        if (plan%cell_count(k) > 0.5_R8) grid(:, k) = grid(:, k)/plan%cell_count(k)
      end do
      call fill_grid(plan, grid)
      do k = 1, size(plan%tile%all)
        tiles_all((k-1)*nf+1:k*nf) = grid(:, plan%tile%all(k))
      end do
    end if
    root_stage = MPI_Wtime() - root_stage
    call scatter_points(plan%tile, plan%comm, tiles_all, tile)
  end subroutine cells_to_grid

  !> @brief Preenche as caixas vazias de todos os campos (PET 0).
  subroutine fill_grid(plan, grid)
    type(exchange_plan_t), intent(in) :: plan
    real(R8), intent(inout) :: grid(:,:)
    real(R8), allocatable :: buf(:,:), counts(:,:)
    real(R8) :: total(size(grid, 1))
    integer :: f, h, k, n_pos, n_pre

    if (plan%nx <= ITERATIVE_FILL_MAX_NX) then
      do f = 1, size(grid, 1)
        buf    = reshape(grid(f, :), [plan%nx, plan%ny])
        counts = reshape(plan%cell_count, [plan%nx, plan%ny])
        call fill_empty_bins(12, buf, counts, n_pre, n_pos)
        grid(f, :) = reshape(buf, [plan%nx*plan%ny])
      end do
      return
    end if
    do h = 1, size(plan%hole)
      total = 0.0_R8
      do k = plan%first(h), plan%first(h+1) - 1
        total = total + grid(:, plan%source(k))
      end do
      grid(:, plan%hole(h)) = total/real(plan%first(h+1) - plan%first(h), R8)
    end do
  end subroutine fill_grid

  !> @brief Volta: porção local da grade ao valor do ponto de cada célula.
  !!
  !! @param[in]  plan    plano
  !! @param[in]  tile    (ponto local em column-major, campo)
  !! @param[out] values  (célula, campo)
  subroutine grid_to_cells(plan, tile, values)
    type(exchange_plan_t), intent(in) :: plan
    real(R8), intent(in)  :: tile(:,:)
    real(R8), intent(out) :: values(:,:)
    real(R8), allocatable :: tiles_all(:), grid(:,:), cells_all(:), tile_by_point(:,:)
    integer :: ierr, k, nf

    nf = size(tile, 2)
    tile_by_point = transpose(tile)
    allocate(tiles_all(nf*size(plan%tile_west%all)), cells_all(nf*size(plan%cells%all)))
    call MPI_Gatherv(tile_by_point, size(tile_by_point), MPI_DOUBLE_PRECISION, tiles_all, &
                     nf*plan%tile_west%counts, nf*plan%tile_west%offsets, MPI_DOUBLE_PRECISION, &
                     0, plan%comm, ierr)
    if (plan%rank == 0) then
      allocate(grid(nf, plan%nx*plan%ny))
      do k = 1, size(plan%tile_west%all)
        grid(:, plan%tile_west%all(k)) = tiles_all((k-1)*nf+1:k*nf)
      end do
      do k = 1, size(plan%cells%all)
        cells_all((k-1)*nf+1:k*nf) = grid(:, plan%cells%all(k))
      end do
    end if
    call scatter_points(plan%cells, plan%comm, cells_all, values)
  end subroutine grid_to_cells

  !> @brief Entrega a cada PET os seus pontos, todos os campos numa mensagem.
  subroutine scatter_points(points, comm, all_values, local)
    type(point_list_t), intent(in) :: points
    integer,  intent(in)  :: comm
    real(R8), intent(in)  :: all_values(:)
    real(R8), intent(out) :: local(:,:)
    real(R8), allocatable :: by_point(:,:)
    integer :: ierr, nf

    nf = size(local, 2)
    allocate(by_point(nf, size(points%local)))
    call MPI_Scatterv(all_values, nf*points%counts, nf*points%offsets, MPI_DOUBLE_PRECISION, &
                      by_point, size(by_point), MPI_DOUBLE_PRECISION, 0, comm, ierr)
    local = transpose(by_point)
  end subroutine scatter_points

end module troca_agrupada_mod
