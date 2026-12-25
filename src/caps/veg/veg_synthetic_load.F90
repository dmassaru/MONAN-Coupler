!> @file veg_synthetic_load.F90
!! @brief Carga de cálculo artificial do componente sintético de vegetação.
!!
!! Faz as vezes do cálculo por coluna de um modelo de vegetação: em cada
!! célula, n_iterations passos de uma relaxação não linear de uma variável de
!! estado em direção ao valor de entrada. Cada passo depende do anterior, de
!! modo que o tempo cresce em proporção a células x iterações. O estado
!! começa no próprio valor de entrada, que é o ponto fixo da relaxação: a
!! saída é igual à entrada com qualquer carga, e só o tempo muda.
!!
!! Cálculo puro, sem ESMF nem MPI, testado em tests/unit/test_veg.F90.
!!
!! INPE / CGCT / DIMNT, GT Acoplamento de Modelos.

module veg_synthetic_load_mod

  use, intrinsic :: iso_fortran_env, only : real64

  implicit none
  private

  public :: veg_synthetic_load

  real(real64), parameter :: RATE = 0.01_real64   !< fração relaxada por passo

contains

  !> @brief Gasta n_iterations passos de cálculo por célula e devolve a entrada.
  !!
  !! @param[in]  n_iterations  passos por célula (0: só copia)
  !! @param[in]  input         valores de entrada
  !! @param[out] output        valores de saída, iguais aos de entrada
  pure subroutine veg_synthetic_load(n_iterations, input, output)
    integer,      intent(in)  :: n_iterations
    real(real64), intent(in)  :: input(:,:)
    real(real64), intent(out) :: output(:,:)
    integer :: i, j

    do j = 1, size(input, 2)
      do i = 1, size(input, 1)
        output(i,j) = relax(n_iterations, input(i,j))
      end do
    end do
  end subroutine veg_synthetic_load

  !> @brief Estado de uma célula depois de n_iterations passos.
  !!
  !! @param[in] n_iterations  passos
  !! @param[in] target_value  valor de entrada, para onde o estado relaxa
  pure function relax(n_iterations, target_value) result(state)
    integer,      intent(in) :: n_iterations
    real(real64), intent(in) :: target_value
    real(real64) :: state, gap
    integer :: n

    state = target_value
    do n = 1, n_iterations
      gap = target_value - state
      state = state + RATE*gap/(1.0_real64 + gap*gap)
    end do
  end function relax

end module veg_synthetic_load_mod
