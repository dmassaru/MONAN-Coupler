!> @file simulated_atmosphere.F90
!! @brief Atmosfera simulada para o teste da vegetação sintética (tests/veg).
!!
!! Tem o nome e as rotinas públicas de mpas_atm_model_mod, a interface entre
!! o cap e o MONAN-A, e é ligada no lugar dele: o cap, o adaptador e a média
!! por caixa são os do acoplador. As células são os 40962 pontos de uma
!! espiral de Fibonacci na esfera, divididos em faixas entre os PETs. A cada
!! passo, os campos de superfície andam um pouco em direção ao contorno
!! recebido do mediador; assim, qualquer valor da vegetação que chegasse ao
!! contorno mudaria a exportação dos passos seguintes.
module mpas_atm_model_mod

  use mpi
  use mpas_atm_types_mod, only : MPAS_RKIND, mpas_atm_public_type, mpas_atm_state_type, &
                                 atm_ocean_boundary_type
  use coupler_constants_mod, only : PI

  implicit none
  private

  public :: mpas_atm_init, mpas_atm_init_sfc, mpas_atm_run, mpas_atm_final

  integer, parameter :: N_CELLS = 40962
  integer, parameter :: rk = MPAS_RKIND

contains

  !> @brief Cria as células do PET e os campos de superfície.
  subroutine mpas_atm_init(atm_public, atm_state, atm_bnd, dt_seconds, config_dir, mpi_comm, rc)
    type(mpas_atm_public_type),        intent(inout) :: atm_public
    type(mpas_atm_state_type), target, intent(inout) :: atm_state
    type(atm_ocean_boundary_type),     intent(inout) :: atm_bnd
    integer,          intent(in)  :: dt_seconds
    character(len=*), intent(in)  :: config_dir
    integer,          intent(in)  :: mpi_comm
    integer,          intent(out) :: rc
    integer :: rank, npet, first, last, n, k, g

    call MPI_Comm_rank(mpi_comm, rank, rc)
    call MPI_Comm_size(mpi_comm, npet, rc)
    rc = 0
    atm_state%mpi_comm = mpi_comm
    first = rank*N_CELLS/npet + 1
    last  = (rank + 1)*N_CELLS/npet
    n = last - first + 1
    atm_public%nCells = n
    atm_public%nCellsSolve = n
    allocate(atm_public%lonCell(n), atm_public%latCell(n))
    do k = 1, n
      g = first + k - 1
      atm_public%latCell(k) = asin(1.0_rk - (2*g - 1)/real(N_CELLS, rk))
      atm_public%lonCell(k) = modulo(g*real(PI, rk)*(3.0_rk - sqrt(5.0_rk)), 2.0_rk*real(PI, rk))
    end do
    allocate(atm_public%t2m(n), atm_public%q2m(n), atm_public%u10(n), atm_public%v10(n))
    allocate(atm_public%pslv(n), atm_public%swdn_sfc(n), atm_public%lwdn_sfc(n))
    allocate(atm_public%prec_rain(n), atm_public%prec_snow(n), atm_public%shflx(n), atm_public%lhflx(n))
    allocate(atm_public%taux_sfc(n), atm_public%tauy_sfc(n))
    atm_public%t2m  = 250.0_rk + 50.0_rk*cos(atm_public%latCell)
    atm_public%q2m  = 0.001_rk + 0.015_rk*cos(atm_public%latCell)**2
    atm_public%u10  = 8.0_rk*sin(3.0_rk*atm_public%latCell)
    atm_public%v10  = 3.0_rk*sin(atm_public%lonCell)
    atm_public%pslv = 101325.0_rk + 1000.0_rk*cos(2.0_rk*atm_public%lonCell)
    atm_public%swdn_sfc = 400.0_rk*cos(atm_public%latCell)
    atm_public%lwdn_sfc = 300.0_rk
    atm_public%prec_rain = 1.0e-5_rk
    atm_public%prec_snow = 0.0_rk
    atm_public%shflx = 20.0_rk
    atm_public%lhflx = 80.0_rk
    atm_public%taux_sfc = 0.05_rk
    atm_public%tauy_sfc = 0.01_rk
    allocate(atm_bnd%sst(n), atm_bnd%ice_fraction(n), atm_bnd%uocn(n), atm_bnd%vocn(n), &
             atm_bnd%zorl(n), atm_bnd%alb(n), atm_bnd%omask(n))
    atm_bnd%sst = 290.0_rk
    atm_bnd%ice_fraction = 0.0_rk
    atm_bnd%uocn = 0.0_rk
    atm_bnd%vocn = 0.0_rk
    atm_bnd%zorl = 0.01_rk
    atm_bnd%alb = 0.08_rk
    atm_bnd%omask = 1.0_rk
  end subroutine mpas_atm_init

  !> @brief Campos de superfície do instante inicial: os de mpas_atm_init.
  subroutine mpas_atm_init_sfc(atm_public, atm_state, rc)
    type(mpas_atm_public_type), intent(inout) :: atm_public
    type(mpas_atm_state_type),  intent(inout) :: atm_state
    integer,                    intent(out)   :: rc
    rc = 0
  end subroutine mpas_atm_init_sfc

  !> @brief Um intervalo de acoplamento: relaxação para o contorno recebido.
  subroutine mpas_atm_run(atm_public, atm_state, atm_bnd, dt_coupling, rc)
    type(mpas_atm_public_type),        intent(inout) :: atm_public
    type(mpas_atm_state_type), target, intent(inout) :: atm_state
    type(atm_ocean_boundary_type),     intent(in)    :: atm_bnd
    integer,                           intent(in)    :: dt_coupling
    integer,                           intent(out)   :: rc
    real(rk) :: rate

    rc = 0
    rate = dt_coupling/86400.0_rk
    atm_public%t2m = atm_public%t2m + rate*(atm_bnd%sst - atm_public%t2m)
    atm_public%q2m = atm_public%q2m*(1.0_rk + 0.1_rk*rate*(0.3_rk - atm_bnd%ice_fraction))
    atm_public%u10 = atm_public%u10 + rate*(atm_bnd%uocn - atm_bnd%zorl*atm_public%u10)
    atm_public%v10 = atm_public%v10 + rate*(atm_bnd%vocn - atm_bnd%zorl*atm_public%v10)
    atm_public%swdn_sfc = atm_public%swdn_sfc*(1.0_rk - 0.01_rk*rate*atm_bnd%alb)
  end subroutine mpas_atm_run

  !> @brief Nada a finalizar.
  subroutine mpas_atm_final(atm_public, atm_state, atm_bnd, rc)
    type(mpas_atm_public_type),        intent(inout) :: atm_public
    type(mpas_atm_state_type), target, intent(inout) :: atm_state
    type(atm_ocean_boundary_type),     intent(inout) :: atm_bnd
    integer,                           intent(out)   :: rc
    rc = 0
  end subroutine mpas_atm_final

end module mpas_atm_model_mod
