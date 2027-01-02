!> @file test_grid_exchange.F90
!! @brief Teste com valor esperado da troca entre as células MPAS e a grade do cap.
!!
!! Programa MPI. Com a grade de exchange_res_deg (nuopc.input do diretório),
!! chama as rotinas do adaptador com vários campos juntos e confere, bit a bit:
!!   state_set_fields  contra uma conta direta feita no PET 0 com todas as
!!                     células: soma por PET, soma dos PETs em ordem, média e
!!                     preenchimento. Cada PET tem células em toda a esfera,
!!                     e muitas caixas têm células de mais de um;
!!   state_get_fields  cada célula recebe o valor da caixa do seu centro; ponto
!!                     com FILL ou NaN, e campo ausente do State, deixam o
!!                     valor anterior.
!!
!! Saída: PASSOU/FALHOU por caso, no PET 0; código 1 se algum falhar.
program test_grid_exchange
  use ESMF
  use mpi
  use mpas_atm_types_mod,     only : mpas_atm_public_type, MPAS_RKIND
  use mpas_adapter_mod,       only : mpas_create_grid, mpas_exchange_plan, state_get_fields, state_set_fields
  use mpas_grid_exchange_mod, only : exchange_plan_t
  use mpas_cell_binning_mod,  only : fill_empty_bins
  use mpas_nearest_fill_mod,  only : nearest_map, fill_from_map
  use coupler_config_mod,     only : config_read, cfg_exchange_nx, cfg_exchange_ny
  implicit none

  integer,  parameter :: R8 = ESMF_KIND_R8
  integer,  parameter :: NF = 3
  real(R8), parameter :: PI = acos(-1.0_R8)
  character(len=8), parameter :: names(NF) = [character(len=8) :: 'campo_a', 'ausente', 'campo_b']
  type(ESMF_VM)    :: vm
  type(ESMF_Grid)  :: grid
  type(ESMF_State) :: state
  type(ESMF_Field) :: field(NF)
  type(mpas_atm_public_type) :: pub
  type(exchange_plan_t) :: plan
  real(MPAS_RKIND), allocatable :: cells(:,:)
  integer :: comm, k, n, n_failures, n_pets, nx, ny, rank, rc

  call ESMF_Initialize(defaultLogFileName='teste_troca', logkindflag=ESMF_LOGKIND_MULTI, vm=vm, rc=rc)
  call ESMF_VMGet(vm, localPet=rank, petCount=n_pets, mpiCommunicator=comm, rc=rc)
  call config_read(rc, 'nuopc.input')
  nx = cfg_exchange_nx
  ny = cfg_exchange_ny
  n_failures = 0

  n = 9000 + 700 * rank
  pub%nCells = n
  pub%nCellsSolve = n - 5            ! as 5 últimas são de halo e não contam
  allocate(pub%lonCell(n), pub%latCell(n))
  pub%lonCell = [(real(2.0_R8*PI*fraction(k, 0.618033988749895_R8), MPAS_RKIND), k = 1, n)]
  pub%latCell = [(real(asin(2.0_R8*fraction(k, 0.754877666246693_R8) - 1.0_R8), MPAS_RKIND), k = 1, n)]
  n = n - 5
  allocate(cells(n, NF))
  do k = 1, NF
    cells(:, k) = real(k*273.15_R8 + sin(pub%lonCell(1:n)*k)/3.0_R8 + pub%latCell(1:n), MPAS_RKIND)
  end do

  call mpas_create_grid(grid, rc)
  call check('grade criada', rc == ESMF_SUCCESS)
  state = ESMF_StateCreate(name='troca', rc=rc)
  do k = 1, NF, 2
    field(k) = ESMF_FieldCreate(grid, typekind=ESMF_TYPEKIND_R8, staggerloc=ESMF_STAGGERLOC_CENTER, &
                                name=trim(names(k)), rc=rc)
    call ESMF_StateAdd(state, [field(k)], rc=rc)
  end do
  call mpas_exchange_plan(grid, pub, plan, rc)
  call check('plano criado', rc == ESMF_SUCCESS)

  call test_cells_to_grid()
  call test_grid_to_cells()

  if (rank == 0 .and. n_failures == 0) write(*, '(A)') 'TODOS OS TESTES PASSARAM'
  call ESMF_Finalize(rc=rc)
  if (n_failures > 0) error stop 1

contains

  !> Sequência quase uniforme em [0, 1), própria de cada PET.
  pure real(R8) function fraction(i, step)
    integer,  intent(in) :: i
    real(R8), intent(in) :: step
    fraction = modulo(i*step + 0.2113_R8*rank, 1.0_R8)
  end function fraction

  subroutine test_cells_to_grid()
    real(R8), allocatable :: expected(:,:), obtained(:,:)

    call state_set_fields(state, names, plan, cells, rc)
    call check('ida: sem erro, com um campo ausente', rc == ESMF_SUCCESS)
    do k = 1, NF, 2
      expected = direct_mean(real(cells(:, k), R8))
      allocate(obtained(nx, ny), source=0.0_R8)
      call ESMF_FieldGather(field(k), farray=obtained, rootPet=0, rc=rc)
      call check('ida: '//trim(names(k))//' igual à conta direta', &
                 rank /= 0 .or. all(transfer(obtained, [1_8]) == transfer(expected, [1_8])))
      deallocate(obtained)
    end do
  end subroutine test_cells_to_grid

  !> Conta direta, na convenção de longitude da grade do cap.
  function direct_mean(values) result(mean)
    real(R8), intent(in) :: values(:)
    real(R8), allocatable :: mean(:,:)
    real(R8), allocatable :: pet_sum(:,:), pet_sums(:,:,:), sums(:,:), counts(:,:), local(:,:), flat(:,:)
    real(R8) :: lon
    integer  :: i, ierr, ipet, j, n_post, n_pre, p

    allocate(pet_sum(nx, ny), local(nx, ny), counts(nx, ny), source=0.0_R8)
    do p = 1, n
      lon = modulo(real(pub%lonCell(p), R8)*180.0_R8/PI, 360.0_R8)
      i = min(nx, int(lon*nx/360.0_R8) + 1)
      j = min(ny, int((real(pub%latCell(p), R8)*180.0_R8/PI + 90.0_R8)*ny/180.0_R8) + 1)
      pet_sum(i, j) = pet_sum(i, j) + values(p)
      local(i, j)   = local(i, j) + 1.0_R8
    end do
    allocate(pet_sums(nx, ny, n_pets))
    call MPI_Gather(pet_sum, nx*ny, MPI_DOUBLE_PRECISION, pet_sums, nx*ny, MPI_DOUBLE_PRECISION, 0, comm, ierr)
    call MPI_Reduce(local, counts, nx*ny, MPI_DOUBLE_PRECISION, MPI_SUM, 0, comm, ierr)
    allocate(mean(nx, ny), source=0.0_R8)
    if (rank /= 0) return
    allocate(sums(nx, ny), source=0.0_R8)
    do ipet = 1, n_pets
      sums = sums + pet_sums(:, :, ipet)
    end do
    sums = sums / max(counts, 1.0_R8)
    if (nx > 360) then
      flat = reshape(sums, [1, nx*ny])
      call fill_from_map(nearest_map(counts > 0.5_R8), flat)
      sums = reshape(flat, [nx, ny])
    else
      call fill_empty_bins(12, sums, counts, n_pre, n_post)
    end if
    mean = cshift(sums, nx/2, dim=1)
  end function direct_mean

  subroutine test_grid_to_cells()
    real(R8), pointer :: p(:,:)
    real(MPAS_RKIND) :: expected, received(n, NF)
    integer :: c, i, j, n_wrong

    do k = 1, NF, 2
      call ESMF_FieldGet(field(k), farrayPtr=p, rc=rc)
      do j = lbound(p, 2), ubound(p, 2)
        do i = lbound(p, 1), ubound(p, 1)
          p(i, j) = point_value(i, j, k)
        end do
      end do
    end do
    received = -7.0_MPAS_RKIND
    call state_get_fields(state, names, plan, received, rc)
    call check('volta: sem erro, com um campo ausente', rc == ESMF_SUCCESS)
    call check('volta: campo ausente não muda', all(abs(received(:, 2) + 7.0_MPAS_RKIND) <= 0.0_MPAS_RKIND))
    do k = 1, NF, 2
      n_wrong = 0
      do c = 1, n
        i = min(nx, int(modulo(real(pub%lonCell(c), R8)*180.0_R8/PI + 180.0_R8, 360.0_R8)*nx/360.0_R8) + 1)
        j = min(ny, int((real(pub%latCell(c), R8)*180.0_R8/PI + 90.0_R8)*ny/180.0_R8) + 1)
        expected = -7.0_MPAS_RKIND
        if (modulo(i + j, 11) > 1) expected = real(point_value(i, j, k), MPAS_RKIND)
        if (.not. abs(received(c, k) - expected) <= 0.0_MPAS_RKIND) n_wrong = n_wrong + 1
      end do
      call check('volta: '//trim(names(k))//', FILL e NaN mantêm o valor', n_wrong == 0)
    end do
  end subroutine test_grid_to_cells

  !> Valor do ponto (i, j) do campo f; FILL e NaN em diagonais.
  pure real(R8) function point_value(i, j, f)
    use, intrinsic :: ieee_arithmetic, only : ieee_value, ieee_quiet_nan
    integer, intent(in) :: i, j, f
    select case (modulo(i + j, 11))
    case (0)
      point_value = 1.0e20_R8
    case (1)
      point_value = ieee_value(1.0_R8, ieee_quiet_nan)
    case default
      point_value = f*1000.0_R8*j + i/7.0_R8
    end select
  end function point_value

  !> PASSOU se ok em todos os PETs.
  subroutine check(name, ok)
    character(len=*), intent(in) :: name
    logical,          intent(in) :: ok
    logical :: all_ok
    integer :: ierr

    call MPI_Allreduce(ok, all_ok, 1, MPI_LOGICAL, MPI_LAND, comm, ierr)
    if (.not. all_ok) n_failures = n_failures + 1
    if (rank == 0) write(*, '(3A)') merge('PASSOU  ', 'FALHOU  ', all_ok), name
  end subroutine check

end program test_grid_exchange
