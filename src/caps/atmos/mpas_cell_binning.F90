!> @file mpas_cell_binning.F90
!! @brief Média das células MPAS por caixa da grade regular de troca.
!!
!! map_cells_to_regular_grid leva os valores das células MPAS de todos os
!! PETs à grade regular de troca (nx x ny, 360x180 com o padrão de 1 grau),
!! pela média por caixa, em etapas: bin_cells_local, mpas_mpi_comm,
!! ordered_sum_to_root, fill_holes, diagnósticos no log e
!! copy_to_local_grid. O tamanho da grade chega por argumento, ou é o dos
!! vetores recebidos. É o algoritmo da troca 'cap'
!! de ATM@mpas para ATM@atm_cap do mapa de acoplamento; quem o chama é o
!! adaptador do MPAS (mpas_adapter.F90, state_set_field_1d).
!! O acesso ao ESMF_State fica no adaptador, e aqui fica só o algoritmo.

module mpas_cell_binning_mod

  use ESMF
  use coupler_constants_mod, only : RAD2DEG
  use mpi
  use mpas_atm_types_mod, only : MPAS_RKIND
  use coupler_utils_mod, only : ChkErr
  use coupler_log_mod, only : COMP_ATM, log_error, log_debug, log_debug_enabled
  use cpl_grids_mod, only : index_trunc, lon_0to360_floor, center_lon_west180
  use mpas_nearest_fill_mod, only : fill_from_nearest_box
  implicit none
  private

  public :: map_cells_to_regular_grid
  ! Etapas de cálculo de map_cells_to_regular_grid, públicas para os testes
  ! com valor esperado (tests/unit).
  public :: bin_cells_local, fill_empty_bins
  public :: pack_touched_boxes, add_packed_boxes
  public :: PACK_SIZE

  ! Colunas de uma caixa empacotada para o envio ao PET 0
  integer, parameter :: PACK_INDEX = 1   !< posição da caixa na grade, column-major
  integer, parameter :: PACK_SUM   = 2   !< soma das células locais na caixa
  integer, parameter :: PACK_COUNT = 3   !< número de células locais na caixa
  integer, parameter :: PACK_SIZE  = 3

  !> Maior número de longitudes em que as caixas vazias são preenchidas por
  !! passadas (fill_empty_bins): a grade de 1 grau, cujos resultados estão
  !! nas linhas de base. Grades mais finas usam a caixa com célula mais
  !! próxima (fill_from_nearest_box).
  integer, parameter :: ITERATIVE_FILL_MAX_NX = 360

contains

  !> @brief Leva os valores das células MPAS à grade regular de troca (média).
  !!
  !! Etapas: bin_cells_local (soma e contagem locais por caixa),
  !! mpas_mpi_comm (comunicador do componente), ordered_sum_to_root (soma
  !! reprodutível entre PETs, no PET 0), média soma/contagem, fill_holes
  !! (preenchimento das caixas sem célula) e diagnósticos no log, também no
  !! PET 0, difusão do campo pronto e copy_to_local_grid (porção local de
  !! fptr2d, na convenção [-180,180)).
  subroutine map_cells_to_regular_grid(n, lon_rad, lat_rad, data, nx, ny, fldname, fptr2d, rc)
    character(len=*), parameter :: subname = 'state_set_field_1d'
    integer, intent(in) :: n
    character(len=*), intent(in) :: fldname
    integer, intent(inout) :: rc
    real(MPAS_RKIND), intent(in) :: lon_rad(:)
    real(MPAS_RKIND), intent(in) :: lat_rad(:)
    real(MPAS_RKIND), intent(in) :: data(n)
    integer, intent(in) :: nx
    integer, intent(in) :: ny
    real(ESMF_KIND_R8), pointer :: fptr2d(:,:)
    real(ESMF_KIND_R8), allocatable :: buf_global(:,:)
    real(ESMF_KIND_R8), allocatable :: count_global(:,:)
    real(ESMF_KIND_R8), allocatable :: count_local(:,:)
    real(ESMF_KIND_R8), allocatable :: sum_global(:,:)
    real(ESMF_KIND_R8), allocatable :: sum_local(:,:)
    integer :: ierr
    integer :: mpi_comm_use
    integer :: my_rank
    integer :: n_fill_iter
    integer :: n_holes_post
    integer :: n_holes_pre
    type(ESMF_VM) :: vm_local

    allocate(sum_local(nx, ny),   sum_global(nx, ny))
    allocate(count_local(nx, ny), count_global(nx, ny))
    allocate(buf_global(nx, ny))

    ! 1. Acumular valor + contagem por célula regular (várias Voronoi → 1 célula)
    call bin_cells_local(n, lon_rad, lat_rad, data, sum_local, count_local)

    ! 2. Comunicador MPI do VM ESMF (mesmo do MPAS-A)
    call mpas_mpi_comm(subname, vm_local, mpi_comm_use, rc)
    if (rc /= ESMF_SUCCESS) return

    ! 3. Redução das somas e contagens no PET 0 (tiles Voronoi disjuntos por PET)
    call ordered_sum_to_root(sum_local, count_local, sum_global, count_global, &
                             mpi_comm_use)

    ! 4. Média e preenchimento só no PET 0, o único que tem as somas
    call MPI_Comm_rank(mpi_comm_use, my_rank, ierr)
    if (my_rank == 0) then
      ! Dividir soma por contagem (preserva 0 onde contagem=0)
      where (count_global > 0.5_ESMF_KIND_R8)
        buf_global = sum_global / count_global
      elsewhere
        buf_global = 0.0_ESMF_KIND_R8
      end where

      ! Preenchimento espacial das caixas sem célula Voronoi
      call fill_holes(buf_global, count_global, n_fill_iter, n_holes_pre, n_holes_post)
      if (log_debug_enabled()) then
        call log_fill_marker(fldname, n_fill_iter, n_holes_pre, n_holes_post, rc)
        call log_dup_diag(vm_local, fldname, n, count_global, rc)
      end if
    end if
    call MPI_Bcast(buf_global, nx*ny, MPI_DOUBLE_PRECISION, &
                   0, mpi_comm_use, ierr)

    ! 5. Copiar do buffer global para a porção LOCAL da fptr2d.
    call copy_to_local_grid(buf_global, fptr2d)

    deallocate(sum_local, sum_global, count_local, count_global, buf_global)

    ! Fim normal da etapa: rc volta a indicar sucesso (um rc de falha
    ! tolerado acima não interrompe quem chamou a etapa).
    rc = ESMF_SUCCESS
  end subroutine map_cells_to_regular_grid

  !> @brief Soma e contagem, por caixa da grade regular em [0°,360°), das
  !! células MPAS locais deste PET. O tamanho da grade é o de sum_local.
  subroutine bin_cells_local(n, lon_rad, lat_rad, data, sum_local, count_local)
    integer, intent(in) :: n
    real(MPAS_RKIND), intent(in) :: lon_rad(:)
    real(MPAS_RKIND), intent(in) :: lat_rad(:)
    real(MPAS_RKIND), intent(in) :: data(n)
    real(ESMF_KIND_R8), intent(out) :: sum_local(:,:)
    real(ESMF_KIND_R8), intent(out) :: count_local(:,:)
    integer :: icell
    integer :: ig
    integer :: jg
    integer :: nx
    integer :: ny
    real(ESMF_KIND_R8) :: dlat
    real(ESMF_KIND_R8) :: dlon
    real(ESMF_KIND_R8) :: lat_d
    real(ESMF_KIND_R8) :: lon_d

    nx   = size(sum_local, 1)
    ny   = size(sum_local, 2)
    dlon = 360.0_ESMF_KIND_R8 / nx
    dlat = 180.0_ESMF_KIND_R8 / ny
    sum_local    = 0.0_ESMF_KIND_R8
    count_local  = 0.0_ESMF_KIND_R8
    do icell = 1, min(n, size(lon_rad))
      lon_d = real(lon_rad(icell), ESMF_KIND_R8) * RAD2DEG
      lat_d = real(lat_rad(icell), ESMF_KIND_R8) * RAD2DEG
      lon_d = lon_0to360_floor(lon_d)
      ig = index_trunc(lon_d, dlon, nx)
      jg = index_trunc(lat_d + 90.0_ESMF_KIND_R8, dlat, ny)
      sum_local(ig, jg)   = sum_local(ig, jg) + real(data(icell), ESMF_KIND_R8)
      count_local(ig, jg) = count_local(ig, jg) + 1.0_ESMF_KIND_R8
    end do
  end subroutine bin_cells_local

  !> @brief Comunicador MPI do componente em execução (o do MPAS-A).
  !!
  !! Não cair para MPI_COMM_WORLD. No modo concurrent o MPAS roda em
  !! subconjunto próprio de PETs, e as coletivas de ordered_sum_to_root
  !! reúnem os tiles Voronoi disjuntos SOBRE esse subconjunto. Usar
  !! MPI_COMM_WORLD (todos os ranks, inclusive os PETs do OCN, que NÃO
  !! executam este código) travaria o coletivo: deadlock. Um erro de VM é
  !! excepcional; abortar limpo (rc de saída) é preferível a mascarar com um
  !! comunicador errado.
  subroutine mpas_mpi_comm(subname, vm_local, mpi_comm_use, rc)
    character(len=*), intent(in) :: subname
    type(ESMF_VM), intent(out) :: vm_local
    integer, intent(out) :: mpi_comm_use
    integer, intent(inout) :: rc

    call ESMF_VMGetCurrent(vm_local, rc=rc)
    if (rc /= ESMF_SUCCESS) then
      call log_error(COMP_ATM, subname//': falha ESMF_VMGetCurrent no gather Voronoi')
      return
    end if
    call ESMF_VMGet(vm_local, mpiCommunicator=mpi_comm_use, rc=rc)
    if (rc /= ESMF_SUCCESS) then
      call log_error(COMP_ATM, subname//': falha ESMF_VMGet mpiCommunicator no '// &
        'gather Voronoi')
      return
    end if
  end subroutine mpas_mpi_comm

  !> @brief Soma entre PETs, reprodutível, das somas e contagens locais, no PET 0.
  !!
  !! O PET 0 recebe as caixas de todos os PETs e as soma em ordem CRESCENTE
  !! DE RANK, em lugar de MPI_Allreduce(MPI_SUM) ou MPI_Reduce.
  !!
  !! Por quê: é comum que duas células Voronoi caiam na mesma caixa
  !! (linha "DIAG cell_binning coverage" de log_dup_diag). Quando elas estão
  !! em PETs diferentes, a soma daquela caixa é feita entre PETs. Soma de
  !! ponto flutuante não é associativa, e o padrão MPI não exige que a árvore
  !! de redução seja idêntica entre execuções: o resultado poderia variar no
  !! último bit de uma execução para outra. A ordem por rank é fixa e
  !! independe da topologia e do tempo de chegada.
  !!
  !! Cada PET envia só as caixas que têm células suas (pack_touched_boxes):
  !! uma caixa sem célula local contribuiria com zero, que não altera a soma.
  !! Assim, o volume recebido pelo PET 0 depende do número de células da
  !! malha, e não do número de PETs vezes as caixas da grade.
  !!
  !! @param[in]  sum_local     soma local por caixa
  !! @param[in]  count_local   contagem local por caixa
  !! @param[out] sum_global    soma de todos os PETs (definida só no PET 0)
  !! @param[out] count_global  contagem de todos os PETs (definida só no PET 0)
  !! @param[in]  mpi_comm_use  comunicador do componente
  subroutine ordered_sum_to_root(sum_local, count_local, sum_global, count_global, &
                                 mpi_comm_use)
    real(ESMF_KIND_R8), intent(in)  :: sum_local(:,:)
    real(ESMF_KIND_R8), intent(in)  :: count_local(:,:)
    real(ESMF_KIND_R8), intent(out) :: sum_global(:,:)
    real(ESMF_KIND_R8), intent(out) :: count_global(:,:)
    integer, intent(in) :: mpi_comm_use
    integer, allocatable :: offsets(:)
    integer, allocatable :: sizes(:)
    real(ESMF_KIND_R8), allocatable :: packed_all(:,:)
    real(ESMF_KIND_R8), allocatable :: packed_local(:,:)
    integer :: ierr
    integer :: ipet
    integer :: my_rank
    integer :: n_pets
    integer :: n_received

    call MPI_Comm_size(mpi_comm_use, n_pets,  ierr)
    call MPI_Comm_rank(mpi_comm_use, my_rank, ierr)

    call pack_touched_boxes(sum_local, count_local, packed_local)

    ! Tamanhos e deslocamentos são usados só no PET 0, mas precisam existir
    ! como argumentos válidos em todos os PETs.
    allocate(sizes(n_pets), offsets(n_pets))
    sizes = 0
    call MPI_Gather(size(packed_local), 1, MPI_INTEGER, sizes, 1, MPI_INTEGER, &
                    0, mpi_comm_use, ierr)
    offsets(1) = 0
    do ipet = 2, n_pets
      offsets(ipet) = offsets(ipet - 1) + sizes(ipet - 1)
    end do
    n_received = sum(sizes) / PACK_SIZE
    allocate(packed_all(PACK_SIZE, n_received))

    call MPI_Gatherv(packed_local, size(packed_local), MPI_DOUBLE_PRECISION, &
                     packed_all, sizes, offsets, MPI_DOUBLE_PRECISION, &
                     0, mpi_comm_use, ierr)

    ! packed_all está em ordem crescente de rank: ordem fixa, reprodutível.
    if (my_rank == 0) call add_packed_boxes(packed_all, sum_global, count_global)
  end subroutine ordered_sum_to_root

  !> @brief Separa as caixas que têm células deste PET: uma coluna por caixa, com
  !! a posição na grade (column-major), a soma e a contagem.
  !!
  !! A posição e a contagem vão como reais, para que cada PET envie uma só
  !! mensagem; os dois são inteiros pequenos, representados sem erro.
  !!
  !! @param[in]  sum_local    soma local por caixa
  !! @param[in]  count_local  contagem local por caixa
  !! @param[out] packed       caixas com células, (PACK_SIZE, número de caixas)
  pure subroutine pack_touched_boxes(sum_local, count_local, packed)
    real(ESMF_KIND_R8), intent(in) :: sum_local(:,:)
    real(ESMF_KIND_R8), intent(in) :: count_local(:,:)
    real(ESMF_KIND_R8), allocatable, intent(out) :: packed(:,:)
    integer :: ig
    integer :: jg
    integer :: k
    integer :: nx

    nx = size(sum_local, 1)
    allocate(packed(PACK_SIZE, count(count_local > 0.5_ESMF_KIND_R8)))
    k = 0
    do jg = 1, size(sum_local, 2)
      do ig = 1, nx
        if (count_local(ig, jg) > 0.5_ESMF_KIND_R8) then
          k = k + 1
          packed(PACK_INDEX, k) = real((jg - 1) * nx + ig, ESMF_KIND_R8)
          packed(PACK_SUM, k)   = sum_local(ig, jg)
          packed(PACK_COUNT, k) = count_local(ig, jg)
        end if
      end do
    end do
  end subroutine pack_touched_boxes

  !> @brief Soma as caixas empacotadas (pack_touched_boxes) na grade global, na
  !! ordem das colunas de packed. Caixa que não aparece fica com zero.
  !!
  !! @param[in]  packed        caixas de todos os PETs, em ordem de rank
  !! @param[out] sum_global    soma por caixa
  !! @param[out] count_global  contagem por caixa
  pure subroutine add_packed_boxes(packed, sum_global, count_global)
    real(ESMF_KIND_R8), intent(in)  :: packed(:,:)
    real(ESMF_KIND_R8), intent(out) :: sum_global(:,:)
    real(ESMF_KIND_R8), intent(out) :: count_global(:,:)
    integer :: box
    integer :: ig
    integer :: jg
    integer :: k
    integer :: nx

    nx = size(sum_global, 1)
    sum_global   = 0.0_ESMF_KIND_R8
    count_global = 0.0_ESMF_KIND_R8
    do k = 1, size(packed, 2)
      box = nint(packed(PACK_INDEX, k))
      ig  = mod(box - 1, nx) + 1
      jg  = (box - 1) / nx + 1
      sum_global(ig, jg)   = sum_global(ig, jg)   + packed(PACK_SUM, k)
      count_global(ig, jg) = count_global(ig, jg) + packed(PACK_COUNT, k)
    end do
  end subroutine add_packed_boxes

  !> @brief Preenche as caixas sem célula Voronoi, pelo método da resolução da
  !! grade: por passadas até 1 grau (ITERATIVE_FILL_MAX_NX), pela caixa com
  !! célula mais próxima nas mais finas.
  !!
  !! @param[inout] buf_global    valor por caixa
  !! @param[inout] count_global  contagem por caixa
  !! @param[out]   n_iter        máximo de passadas (0 sem passadas)
  !! @param[out]   n_holes_pre   caixas vazias antes
  !! @param[out]   n_holes_post  caixas vazias depois
  subroutine fill_holes(buf_global, count_global, n_iter, n_holes_pre, n_holes_post)
    integer, parameter :: N_FILL_ITER = 12
    real(ESMF_KIND_R8), intent(inout) :: buf_global(:,:)
    real(ESMF_KIND_R8), intent(inout) :: count_global(:,:)
    integer, intent(out) :: n_iter
    integer, intent(out) :: n_holes_pre
    integer, intent(out) :: n_holes_post

    if (size(buf_global, 1) <= ITERATIVE_FILL_MAX_NX) then
      n_iter = N_FILL_ITER
      call fill_empty_bins(n_iter, buf_global, count_global, n_holes_pre, n_holes_post)
    else
      n_iter = 0
      call fill_from_nearest_box(buf_global, count_global, n_holes_pre, n_holes_post)
    end if
  end subroutine fill_holes

  !> @brief Preenche as caixas sem célula Voronoi (count_global < 0,5) com a média
  !! dos vizinhos preenchidos, em n_iter passadas.
  !!
  !! Quando a malha MPAS é mais esparsa que 1°×1°, alguns bins da grade
  !! regular ficam sem nenhum centro Voronoi → count_global=0 → buf=0, com
  !! listras verticais nos campos de fluxo. 12 iterações cobrem lacunas de
  !! até ~12° de largura (a faixa em i_nativo=172..177, no Pacífico, tem ~6°).
  !! A caixa preenchida recebe contagem 0,5 e passa a servir de vizinha na
  !! mesma passada (a ordem dos laços faz parte do resultado). Uma passada que
  !! não preenche nada encerra o laço: as seguintes repetiriam o mesmo estado.
  subroutine fill_empty_bins(n_iter, buf_global, count_global, n_holes_pre, n_holes_post)
    integer, intent(in) :: n_iter
    real(ESMF_KIND_R8), intent(inout) :: buf_global(:,:)
    real(ESMF_KIND_R8), intent(inout) :: count_global(:,:)
    integer, intent(out) :: n_holes_pre
    integer, intent(out) :: n_holes_post
    integer :: di_f
    integer :: dj_f
    integer :: ia_f
    integer :: ii_f
    integer :: ja_f
    integer :: jj_f
    integer :: n_filled
    integer :: n_it
    integer :: n_nbr_f
    integer :: nx
    integer :: ny
    real(ESMF_KIND_R8) :: sum_nbr_f

    nx = size(buf_global, 1)
    ny = size(buf_global, 2)
    n_holes_pre = count(count_global < 0.5_ESMF_KIND_R8)

    do n_it = 1, n_iter
      n_filled = 0
      do jj_f = 1, ny
        do ii_f = 1, nx
          if (count_global(ii_f, jj_f) < 0.5_ESMF_KIND_R8) then
            n_nbr_f   = 0
            sum_nbr_f = 0.0_ESMF_KIND_R8
            do dj_f = -1, 1
              do di_f = -1, 1
                if (di_f == 0 .and. dj_f == 0) cycle
                ia_f = mod(ii_f + di_f - 1 + nx, nx) + 1
                ja_f = max(1, min(jj_f + dj_f, ny))
                if (count_global(ia_f, ja_f) >= 0.5_ESMF_KIND_R8) then
                  sum_nbr_f = sum_nbr_f + buf_global(ia_f, ja_f)
                  n_nbr_f   = n_nbr_f + 1
                end if
              end do
            end do
            if (n_nbr_f > 0) then
              buf_global(ii_f, jj_f)   = sum_nbr_f / real(n_nbr_f, ESMF_KIND_R8)
              count_global(ii_f, jj_f) = 0.5_ESMF_KIND_R8
              n_filled = n_filled + 1
            end if
          end if
        end do
      end do
      if (n_filled == 0) exit
    end do

    n_holes_post = count(count_global < 0.5_ESMF_KIND_R8)
  end subroutine fill_empty_bins

  !> @brief Caixas vazias da grade regular antes e depois do preenchimento
  !! (PET 0, campo Sa_u10m_mpas), linha "DIAG cell_binning fill" de
  !! depuração.
  subroutine log_fill_marker(fldname, n_iter, n_holes_pre, n_holes_post, rc)
    character(len=*), intent(in) :: fldname
    integer, intent(in) :: n_iter
    integer, intent(in) :: n_holes_pre
    integer, intent(in) :: n_holes_post
    integer, intent(inout) :: rc
    integer :: my_pet
    type(ESMF_VM) :: vm_v
    character(len=240) :: vmsg

    call ESMF_VMGetCurrent(vm_v, rc=rc)
    if (rc == ESMF_SUCCESS) then
      call ESMF_VMGet(vm_v, localPet=my_pet, rc=rc)
      rc = ESMF_SUCCESS
      if (my_pet == 0 .and. trim(fldname) == 'Sa_u10m_mpas') then
          write(vmsg, '(A,A,A,I0,A,I0,A,I0,A)') &
            'DIAG cell_binning fill: campo=', &
            trim(fldname), ' buracos_pre_fill=', n_holes_pre, &
            ' buracos_pos_fill=', n_holes_post, &
            ' (N_FILL_ITER=', n_iter, ')'
          call log_debug(COMP_ATM, trim(vmsg))
      end if
    end if
    rc = ESMF_SUCCESS
  end subroutine log_fill_marker

  !> @brief Cobertura e duplicação das células na grade regular (PET 0, campo
  !! Sa_pslv_mpas), linha "DIAG cell_binning coverage" de depuração.
  !! Formato: A,A,A,I0 (3 strings + 1 int); não A,I0 (Fortran é estrito).
  subroutine log_dup_diag(vm_local, fldname, n, count_global, rc)
    type(ESMF_VM), intent(in) :: vm_local
    character(len=*), intent(in) :: fldname
    integer, intent(in) :: n
    real(ESMF_KIND_R8), intent(in) :: count_global(:,:)
    integer, intent(inout) :: rc
    real(ESMF_KIND_R8) :: avg_dup_val
    integer :: my_pet
    integer :: n_cov
    integer :: n_max_dup
    character(len=200) :: msg

    call ESMF_VMGet(vm_local, localPet=my_pet, rc=rc)
    if (my_pet == 0 .and. trim(fldname) == 'Sa_pslv_mpas') then
      n_cov     = int(sum(count_global))
      n_max_dup = int(maxval(count_global))
      avg_dup_val = sum(count_global) / &
        max(1.0_ESMF_KIND_R8, real(count(count_global > 0.5_ESMF_KIND_R8), ESMF_KIND_R8))
      write(msg,'(3A,I0,A,I0,A,I0,A,F8.4)') &
        'DIAG cell_binning coverage: campo=', trim(fldname), ' n_local=', n, &
        '  cells_cov=',  n_cov, &
        '  max_dup=',    n_max_dup, &
        '  avg_dup=',    avg_dup_val
      call log_debug(COMP_ATM, trim(msg))
    end if
  end subroutine log_dup_diag

  !> @brief Copia do buffer global (convenção [0°,360°)) para a porção LOCAL de
  !! fptr2d, cuja grade (mpas_create_grid) usa a convenção [-180°,180°):
  !! coordX(ii) = -180+(ii-0.5)*dlon. No buffer, o bin ig corresponde à faixa
  !! [(ig-1)*dlon, ig*dlon). A cópia direta fptr2d(ii)=buf_global(ii)
  !! poria o dado do primeiro bin na posição -180°+dlon/2, um deslocamento de 180°.
  !!
  !! Para cada índice global ii da grade [-180,180), calcula-se a longitude
  !! geográfica correspondente, convertida para [0,360), e usa-se o bin
  !! correto de buf_global:
  !!   lon_ii  = -180 + (ii - 0.5) * dlon       [graus, pode ser negativo]
  !!   lon_0360 = lon_ii + 360  se lon_ii < 0   [graus, em [0,360)]
  !!   ig_buf   = int(lon_0360 / dlon) + 1       [índice em buf_global]
  !!
  !!   Exemplos, com 1 grau:
  !!   ii=1   → lon=-179.5° → lon_0360=180.5° → ig_buf=181
  !!   ii=181 → lon=  0.5°  → lon_0360=  0.5° → ig_buf=  1
  !!   ii=360 → lon=179.5°  → lon_0360=179.5° → ig_buf=180
  subroutine copy_to_local_grid(buf_global, fptr2d)
    real(ESMF_KIND_R8), intent(in) :: buf_global(:,:)
    real(ESMF_KIND_R8), pointer :: fptr2d(:,:)
    integer :: ig_buf
    integer :: ii
    integer :: jj
    integer :: nx
    real(ESMF_KIND_R8) :: dlon
    real(ESMF_KIND_R8) :: lon_0360_d
    real(ESMF_KIND_R8) :: lon_ii_d

    nx   = size(buf_global, 1)
    dlon = 360.0_ESMF_KIND_R8 / nx
    fptr2d = 0.0_ESMF_KIND_R8
    do jj = lbound(fptr2d,2), ubound(fptr2d,2)
      do ii = lbound(fptr2d,1), ubound(fptr2d,1)
        if (ii >= 1 .and. ii <= nx .and. jj >= 1 .and. jj <= size(buf_global, 2)) then
            lon_ii_d   = center_lon_west180(ii, nx)
            lon_0360_d = lon_ii_d
            if (lon_0360_d < 0.0_ESMF_KIND_R8) lon_0360_d = lon_0360_d + 360.0_ESMF_KIND_R8
            ig_buf     = index_trunc(lon_0360_d, dlon, nx)
            fptr2d(ii, jj) = buf_global(ig_buf, jj)
        end if
      end do
    end do
  end subroutine copy_to_local_grid

end module mpas_cell_binning_mod
