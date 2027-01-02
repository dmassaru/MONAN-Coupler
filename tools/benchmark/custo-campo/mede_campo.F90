!> @file mede_campo.F90
!! @brief Mede, etapa por etapa, o custo de um campo entre as células e a grade do cap.
!!
!! Programa MPI independente do MONAN-A e do oceano. Cria a grade do cap com o
!! tamanho de exchange_res_deg (nuopc.input do diretório), distribui células
!! sintéticas entre os PETs em blocos compactos e mede:
!!   1. as rotinas reais do cap, state_set_field_1d (ida) e state_get_field_1d
!!      (volta), um campo por vez;
!!   2. as etapas delas, refeitas aqui com as mesmas chamadas;
!!   3. o protótipo de troca_agrupada.F90, com N_FIELDS campos juntos.
!! Confere que 3 dá os mesmos valores que 1, bit a bit.
!!
!! Saída: linhas 'CAMPO;...' separadas por ';', em ms por campo, com a mediana
!! das repetições para o PET mais rápido, o mais lento e o PET 0. Uma barreira
!! antes de cada medida alinha os PETs.
!!
!! Uso: mpiexec -n PETS ./mede_campo [CELULAS]   (padrão: 163842, a malha de 60 km)
!!
!! INPE / CGCT / DIMNT, GT Acoplamento de Modelos.
program mede_campo

  use ESMF
  use mpi
  use coupler_config_mod,    only : config_read, cfg_exchange_nx, cfg_exchange_ny
  use mpas_atm_types_mod,    only : MPAS_RKIND
  use mpas_adapter_mod,      only : mpas_create_grid, state_get_field_1d, state_set_field_1d
  use mpas_cell_binning_mod, only : bin_cells_local, pack_touched_boxes, add_packed_boxes, &
                                    fill_empty_bins, PACK_SIZE
  use mpas_nearest_fill_mod, only : fill_from_nearest_box
  use troca_agrupada_mod,    only : exchange_plan_t, exchange_plan_create, cells_to_grid, grid_to_cells
  implicit none

  integer, parameter :: R8 = ESMF_KIND_R8
  integer, parameter :: N_FIELDS = 6       !< campos por sentido, como nas rodadas v6
  integer, parameter :: N_REP    = 21      !< repetições medidas
  integer, parameter :: N_WARM   = 3       !< repetições descartadas
  integer, parameter :: MAX_STAGES = 20
  integer, parameter :: ITERATIVE_FILL_MAX_NX = 360   !< o de mpas_cell_binning

  character(len=24) :: stage_name(MAX_STAGES) = ''
  real(R8) :: elapsed(N_REP, MAX_STAGES) = 0.0_R8
  integer  :: n_stages = 0, rep = 0

  type(ESMF_VM)    :: vm
  type(ESMF_Grid)  :: grid
  type(ESMF_State) :: state
  type(ESMF_Field) :: field(N_FIELDS)
  type(exchange_plan_t) :: plan
  character(len=16) :: names(N_FIELDS), text
  real(MPAS_RKIND), allocatable :: lon(:), lat(:), values(:,:), back(:)
  real(R8), allocatable :: tile(:,:), cells(:,:), values_r8(:,:)
  real(R8), pointer :: p(:,:)
  real(R8) :: t0, root_stage, plan_time
  integer :: comm, f, ierr, n_cells, n_pets, n_total, n_wrong, rank, rc

  call ESMF_Initialize(defaultLogFileName='mede_campo', logkindflag=ESMF_LOGKIND_MULTI_ON_ERROR, &
                       vm=vm, rc=rc)
  call check_rc('ESMF_Initialize')
  call ESMF_VMGet(vm, localPet=rank, petCount=n_pets, mpiCommunicator=comm, rc=rc)
  call check_rc('ESMF_VMGet')
  n_total = 163842
  if (command_argument_count() > 0) then
    call get_command_argument(1, text)
    read(text, *) n_total
  end if
  call config_read(rc, 'nuopc.input')
  call check_rc('config_read')

  call synthetic_cells()
  call create_state()
  n_wrong = 0
  do rep = 1 - N_WARM, N_REP
    call measure_real()
    call measure_export_stages()
    call measure_import_stages()
    call measure_prototype()
  end do
  call report()
  call ESMF_Finalize(rc=rc)

contains

  subroutine check_rc(what)
    character(len=*), intent(in) :: what
    if (rc == ESMF_SUCCESS) return
    write(*,'(A)') 'ERRO: '//what
    call MPI_Abort(MPI_COMM_WORLD, 1, ierr)
  end subroutine check_rc

  !> Células quase uniformes na esfera (espiral de Fibonacci), repartidas em
  !! faixas de latitude e, em cada faixa, em blocos de longitude.
  subroutine synthetic_cells()
    real(R8), parameter :: PI = acos(-1.0_R8)
    real(R8), allocatable :: lon_band(:)
    integer, allocatable :: order(:)
    integer :: band, first, last, k, k0, k1, n_bands, pet0, pet1

    n_bands = max(1, nint(sqrt(n_pets/2.0_R8)))
    do band = 1, n_bands
      pet0 = (band - 1)*n_pets/n_bands
      pet1 = band*n_pets/n_bands - 1
      if (rank >= pet0 .and. rank <= pet1) exit
    end do
    k0 = int(int(n_total, 8)*pet0/n_pets) + 1
    k1 = int(int(n_total, 8)*(pet1 + 1)/n_pets)
    lon_band = [(modulo(k*PI*(3.0_R8 - sqrt(5.0_R8)), 2.0_R8*PI), k = k0, k1)]
    order = sorted_index(lon_band)
    first = int(int(size(order), 8)*(rank - pet0)/(pet1 - pet0 + 1)) + 1
    last  = int(int(size(order), 8)*(rank - pet0 + 1)/(pet1 - pet0 + 1))
    n_cells = last - first + 1
    allocate(lon(n_cells), lat(n_cells), values(n_cells, N_FIELDS), back(n_cells))
    lon = real(lon_band(order(first:last)), MPAS_RKIND)
    lat = real(asin(1.0_R8 - 2.0_R8*(k0 - 1 + order(first:last) - 0.5_R8)/n_total), MPAS_RKIND)
    do f = 1, N_FIELDS
      values(:, f) = real(280.0_R8 + 20.0_R8*sin(f*lon)*cos(lat) + sin(37.0_R8*lat), MPAS_RKIND)
    end do
    values_r8 = real(values, R8)
  end subroutine synthetic_cells

  !> Índices que põem x em ordem crescente (intercalação).
  recursive function sorted_index(x) result(order)
    real(R8), intent(in) :: x(:)
    integer, allocatable :: order(:), a(:), b(:)
    integer :: i, j, k, half

    allocate(order(size(x)))
    if (size(x) == 1) order = 1
    if (size(x) <= 1) return
    half = size(x)/2
    a = sorted_index(x(:half))
    b = sorted_index(x(half+1:)) + half
    i = 1
    j = 1
    do k = 1, size(x)
      if (j > size(b)) then
        order(k) = a(i); i = i + 1
      else if (i > size(a)) then
        order(k) = b(j); j = j + 1
      else if (x(a(i)) <= x(b(j))) then
        order(k) = a(i); i = i + 1
      else
        order(k) = b(j); j = j + 1
      end if
    end do
  end function sorted_index

  subroutine create_state()
    call mpas_create_grid(grid, rc)
    call check_rc('mpas_create_grid')
    state = ESMF_StateCreate(name='mede_campo', rc=rc)
    do f = 1, N_FIELDS
      write(names(f), '(A,I0)') 'campo_', f
      field(f) = ESMF_FieldCreate(grid, typekind=ESMF_TYPEKIND_R8, &
                                  staggerloc=ESMF_STAGGERLOC_CENTER, name=trim(names(f)), rc=rc)
      call check_rc('ESMF_FieldCreate')
      call ESMF_StateAdd(state, [field(f)], rc=rc)
      call check_rc('ESMF_StateAdd')
    end do
    call ESMF_FieldGet(field(1), farrayPtr=p, rc=rc)
    call check_rc('ESMF_FieldGet')
    allocate(tile(size(p), N_FIELDS), cells(n_cells, N_FIELDS))
    call start()
    call exchange_plan_create(plan, comm, cfg_exchange_nx, cfg_exchange_ny, real(lon, R8), &
                              real(lat, R8), lbound(p), ubound(p))
    plan_time = MPI_Wtime() - t0
  end subroutine create_state

  subroutine start()
    call MPI_Barrier(comm, ierr)
    t0 = MPI_Wtime()
  end subroutine start

  !> Guarda o tempo desde start, ou seconds, dividido por n campos.
  subroutine stop_stage(name, n, seconds)
    character(len=*), intent(in) :: name
    integer, intent(in) :: n
    real(R8), intent(in), optional :: seconds
    real(R8) :: dt
    integer :: s

    dt = MPI_Wtime() - t0
    if (present(seconds)) dt = seconds
    if (rep < 1) return
    do s = 1, n_stages
      if (stage_name(s) == name) exit
    end do
    if (s > n_stages) then
      n_stages = s
      stage_name(s) = name
    end if
    elapsed(rep, s) = 1.0e3_R8*dt/n
  end subroutine stop_stage

  subroutine measure_real()
    call start()
    do f = 1, N_FIELDS
      call state_set_field_1d(state, trim(names(f)), n_cells, values(:, f), rc, lon, lat)
      call check_rc('state_set_field_1d')
    end do
    call stop_stage('ida_real', N_FIELDS)
    call start()
    do f = 1, N_FIELDS
      call state_get_field_1d(state, trim(names(f)), n_cells, back, rc, lon, lat)
      call check_rc('state_get_field_1d')
    end do
    call stop_stage('volta_real', N_FIELDS)
  end subroutine measure_real

  !> As etapas de map_cells_to_regular_grid, com as mesmas chamadas.
  subroutine measure_export_stages()
    real(R8), allocatable :: s_loc(:,:), c_loc(:,:), s_all(:,:), c_all(:,:), buf(:,:)
    real(R8), allocatable :: packed(:,:), packed_all(:,:)
    integer :: sizes(n_pets), offsets(n_pets), k, nx, ny, n_pre, n_pos

    nx = cfg_exchange_nx
    ny = cfg_exchange_ny
    call start()
    allocate(s_loc(nx,ny), c_loc(nx,ny), s_all(nx,ny), c_all(nx,ny), buf(nx,ny))
    call bin_cells_local(n_cells, lon, lat, values(:,1), s_loc, c_loc)
    call pack_touched_boxes(s_loc, c_loc, packed)
    call stop_stage('ida_1_caixas_locais', 1)
    call start()
    call MPI_Gather(size(packed), 1, MPI_INTEGER, sizes, 1, MPI_INTEGER, 0, comm, ierr)
    if (rank /= 0) sizes = 0
    offsets = [(sum(sizes(1:k-1)), k = 1, n_pets)]
    allocate(packed_all(PACK_SIZE, sum(sizes)/PACK_SIZE))
    call MPI_Gatherv(packed, size(packed), MPI_DOUBLE_PRECISION, packed_all, sizes, offsets, &
                     MPI_DOUBLE_PRECISION, 0, comm, ierr)
    call stop_stage('ida_2_reunir', 1)
    call start()
    if (rank == 0) then
      call add_packed_boxes(packed_all, s_all, c_all)
      where (c_all > 0.5_R8)
        buf = s_all/c_all
      elsewhere
        buf = 0.0_R8
      end where
    end if
    call stop_stage('ida_3_soma_e_media', 1)
    call start()
    if (rank == 0) then
      if (nx <= ITERATIVE_FILL_MAX_NX) then
        call fill_empty_bins(12, buf, c_all, n_pre, n_pos)
      else
        call fill_from_nearest_box(buf, c_all, n_pre, n_pos)
      end if
    end if
    call stop_stage('ida_4_preencher', 1)
    call start()
    call MPI_Bcast(buf, nx*ny, MPI_DOUBLE_PRECISION, 0, comm, ierr)
    call stop_stage('ida_5_difundir', 1)
  end subroutine measure_export_stages

  !> As etapas de state_get_field_1d, com as mesmas chamadas.
  subroutine measure_import_stages()
    real(R8), allocatable :: buf2d(:,:), buf1d(:)
    integer :: nx, ny

    nx = cfg_exchange_nx
    ny = cfg_exchange_ny
    call start()
    allocate(buf2d(nx, ny))
    buf2d = 1.0e20_R8
    call stop_stage('volta_1_zerar', 1)
    call start()
    call ESMF_FieldGather(field(1), farray=buf2d, rootPet=0, rc=rc)
    call check_rc('ESMF_FieldGather')
    call stop_stage('volta_2_reunir', 1)
    call start()
    allocate(buf1d(nx*ny))
    if (rank == 0) buf1d = reshape(buf2d, [nx*ny])
    call ESMF_VMBroadcast(vm, buf1d, nx*ny, 0, rc=rc)
    call check_rc('ESMF_VMBroadcast')
    call stop_stage('volta_3_difundir', 1)
    call start()
    buf2d = reshape(buf1d, [nx, ny])
    call stop_stage('volta_4_copiar', 1)
  end subroutine measure_import_stages

  !> O protótipo, e a comparação dele com o resultado das rotinas reais.
  subroutine measure_prototype()
    call start()
    call cells_to_grid(plan, values_r8, tile, root_stage)
    call stop_stage('ida_prototipo', N_FIELDS)
    call stop_stage('ida_prototipo_pet0', N_FIELDS, root_stage)
    call start()
    call grid_to_cells(plan, tile, cells)
    call stop_stage('volta_prototipo', N_FIELDS)
    do f = 1, N_FIELDS
      call ESMF_FieldGet(field(f), farrayPtr=p, rc=rc)
      call check_rc('ESMF_FieldGet')
      n_wrong = n_wrong + count(transfer(p, [1_8]) /= transfer(tile(:, f), [1_8]))
    end do
    n_wrong = n_wrong + count(back /= real(cells(:, N_FIELDS), MPAS_RKIND))
  end subroutine measure_prototype

  subroutine report()
    real(R8) :: fastest(N_REP), slowest(N_REP)
    integer :: s, total_wrong

    do s = 1, n_stages
      call MPI_Reduce(elapsed(:, s), fastest, N_REP, MPI_DOUBLE_PRECISION, MPI_MIN, 0, comm, ierr)
      call MPI_Reduce(elapsed(:, s), slowest, N_REP, MPI_DOUBLE_PRECISION, MPI_MAX, 0, comm, ierr)
      if (rank == 0) write(*,'(A,2(";",I0),";",A,3(";",F0.4))') 'CAMPO', n_pets, cfg_exchange_nx, &
        trim(stage_name(s)), median(fastest), median(slowest), median(elapsed(:, s))
    end do
    call MPI_Reduce(n_wrong, total_wrong, 1, MPI_INTEGER, MPI_SUM, 0, comm, ierr)
    if (rank /= 0) return
    write(*,'(A,2(";",I0),A,F0.1)') 'PLANO', n_pets, cfg_exchange_nx, ';ms uma vez;', 1.0e3_R8*plan_time
    write(*,'(A,2(";",I0),A,I0)') 'DIFERENTES', n_pets, cfg_exchange_nx, ';valores;', total_wrong
  end subroutine report

  real(R8) function median(x)
    real(R8), intent(in) :: x(N_REP)
    integer :: order(N_REP)
    order = sorted_index(x)
    median = x(order((N_REP + 1)/2))
  end function median

end program mede_campo
