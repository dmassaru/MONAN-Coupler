!> @file mede_campo.F90
!! @brief Mede o custo de um campo entre as células e a grade do cap.
!!
!! Programa MPI independente do MONAN-A e do oceano. Cria a grade do cap com o
!! tamanho de exchange_res_deg (nuopc.input do diretório), distribui células
!! sintéticas entre os PETs em blocos compactos e mede as rotinas reais do cap,
!! state_set_fields (ida) e state_get_fields (volta), de duas formas:
!!   juntos   N_FIELDS campos numa só troca, como no acoplado;
!!   um_a_um  os mesmos campos, um por troca.
!! Confere que as duas dão os mesmos valores, bit a bit.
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
  use mpas_atm_types_mod,    only : MPAS_RKIND, mpas_atm_public_type
  use mpas_adapter_mod,      only : mpas_create_grid, mpas_exchange_plan, state_get_fields, state_set_fields
  use mpas_grid_exchange_mod, only : exchange_plan_t
  implicit none

  integer, parameter :: R8 = ESMF_KIND_R8
  integer, parameter :: N_FIELDS = 6       !< campos por sentido, como nas rodadas v6
  integer, parameter :: N_REP    = 21      !< repetições medidas
  integer, parameter :: N_WARM   = 3       !< repetições descartadas
  integer, parameter :: MAX_STAGES = 20

  character(len=24) :: stage_name(MAX_STAGES) = ''
  real(R8) :: elapsed(N_REP, MAX_STAGES) = 0.0_R8
  integer  :: n_stages = 0, rep = 0

  type(ESMF_VM)    :: vm
  type(ESMF_Grid)  :: grid
  type(ESMF_State) :: state
  type(ESMF_Field) :: field(N_FIELDS)
  type(mpas_atm_public_type) :: atm_public
  type(exchange_plan_t) :: plan
  character(len=16) :: names(N_FIELDS), text
  real(MPAS_RKIND), allocatable :: values(:,:)
  real(R8), pointer :: p(:,:)
  real(R8) :: t0, plan_time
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
    call measure_exchange()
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
    allocate(atm_public%lonCell(n_cells), atm_public%latCell(n_cells), values(n_cells, N_FIELDS))
    atm_public%nCells = n_cells
    atm_public%nCellsSolve = n_cells
    atm_public%lonCell = real(lon_band(order(first:last)), MPAS_RKIND)
    atm_public%latCell = real(asin(1.0_R8 - 2.0_R8*(k0 - 1 + order(first:last) - 0.5_R8)/n_total), MPAS_RKIND)
    do f = 1, N_FIELDS
      values(:, f) = real(280.0_R8 + 20.0_R8*sin(f*atm_public%lonCell)*cos(atm_public%latCell) &
                          + sin(37.0_R8*atm_public%latCell), MPAS_RKIND)
    end do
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
    call start()
    call mpas_exchange_plan(grid, atm_public, plan, rc)
    call check_rc('mpas_exchange_plan')
    plan_time = MPI_Wtime() - t0
  end subroutine create_state

  subroutine start()
    call MPI_Barrier(comm, ierr)
    t0 = MPI_Wtime()
  end subroutine start

  !> Guarda o tempo desde start, dividido por N_FIELDS.
  subroutine stop_stage(name)
    character(len=*), intent(in) :: name
    real(R8) :: dt
    integer :: s

    dt = MPI_Wtime() - t0
    if (rep < 1) return
    do s = 1, n_stages
      if (stage_name(s) == name) exit
    end do
    if (s > n_stages) then
      n_stages = s
      stage_name(s) = name
    end if
    elapsed(rep, s) = 1.0e3_R8*dt/N_FIELDS
  end subroutine stop_stage

  !> Ida e volta com os campos juntos e um a um, e a comparação entre as duas.
  subroutine measure_exchange()
    real(MPAS_RKIND) :: together(n_cells, N_FIELDS), single(n_cells, N_FIELDS)
    real(R8), allocatable :: tiles(:,:,:)

    together = 0.0_MPAS_RKIND
    single   = 0.0_MPAS_RKIND
    call start()
    call state_set_fields(state, names, plan, values, rc)
    call stop_stage('ida_juntos')
    call check_rc('state_set_fields')
    call start()
    call state_get_fields(state, names, plan, together, rc)
    call stop_stage('volta_juntos')
    call check_rc('state_get_fields')
    do f = 1, N_FIELDS
      call ESMF_FieldGet(field(f), farrayPtr=p, rc=rc)
      call check_rc('ESMF_FieldGet')
      if (f == 1) allocate(tiles(size(p, 1), size(p, 2), N_FIELDS))
      tiles(:, :, f) = p
    end do

    call start()
    do f = 1, N_FIELDS
      call state_set_fields(state, names(f:f), plan, values(:, f:f), rc)
      call check_rc('state_set_fields')
    end do
    call stop_stage('ida_um_a_um')
    call start()
    do f = 1, N_FIELDS
      call state_get_fields(state, names(f:f), plan, single(:, f:f), rc)
      call check_rc('state_get_fields')
    end do
    call stop_stage('volta_um_a_um')
    do f = 1, N_FIELDS
      call ESMF_FieldGet(field(f), farrayPtr=p, rc=rc)
      call check_rc('ESMF_FieldGet')
      n_wrong = n_wrong + count(transfer(p, [1_8]) /= transfer(tiles(:, :, f), [1_8]))
    end do
    n_wrong = n_wrong + count(abs(together - single) > 0.0_MPAS_RKIND)
  end subroutine measure_exchange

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
