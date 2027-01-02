!> @file mpas_veg_exchange.F90
!! @brief Troca do MONAN-A com a vegetação sintética (&nuopc_veg).
!!
!! Os campos sintéticos passam pelo mesmo caminho dos campos reais do cap
!! atmosférico, para que o custo medido seja o do acoplador:
!!   ida    das células à grade do cap por state_set_fields (média por caixa);
!!   volta  da grade do cap às células por state_get_fields.
!! Os campos de cada sentido vão todos numa só troca, como os do oceano.
!! Na ida, cada campo leva um membro de atm_public, só lido. Na volta, os
!! valores ficam num arranjo local, que é descartado: nada chega ao contorno
!! do modelo (atm_bnd), e a física não muda com a vegetação ligada.
!!
!! INPE / CGCT / DIMNT, GT Acoplamento de Modelos.

module mpas_veg_exchange_mod

  use ESMF,               only : ESMF_State
  use mpas_atm_types_mod, only : mpas_atm_public_type, MPAS_RKIND
  use mpas_adapter_mod,   only : state_get_fields, state_set_fields
  use mpas_grid_exchange_mod, only : exchange_plan_t
  use cpl_fields_mod,     only : VEG_FIELDS_IN, VEG_FIELDS_OUT
  use coupler_utils_mod,  only : ChkErr, int_to_str
  use coupler_log_mod,    only : COMP_ATM, log_debug, log_debug_enabled

  implicit none
  private

  public :: mpas_veg_export, mpas_veg_import

contains

  !> @brief Leva n_fields campos sintéticos das células ao exportState.
  !!
  !! @param[in]    atm_public   estado público do MONAN-A
  !! @param[in]    plan         plano da troca (mpas_exchange_plan)
  !! @param[in]    n_fields     campos (os primeiros de VEG_FIELDS_IN)
  !! @param[inout] exportState  State de exportação do cap
  !! @param[out]   rc           ESMF_SUCCESS ou o código do erro
  subroutine mpas_veg_export(atm_public, plan, n_fields, exportState, rc)
    type(mpas_atm_public_type), intent(in)    :: atm_public
    type(exchange_plan_t),      intent(in)    :: plan
    integer,                    intent(in)    :: n_fields
    type(ESMF_State),           intent(inout) :: exportState
    integer,                    intent(out)   :: rc

    real(MPAS_RKIND), allocatable :: values(:,:)
    integer :: k

    allocate(values(plan%n_cells, n_fields))
    do k = 1, n_fields
      call sample_member(atm_public, k, values(:, k))
    end do
    call state_set_fields(exportState, VEG_FIELDS_IN(1:n_fields), plan, values, rc)
    if (ChkErr(rc, __LINE__, __FILE__)) return
  end subroutine mpas_veg_export

  !> @brief Traz n_fields campos sintéticos do importState às células e os
  !! descarta. Com log_level='debug', registra a faixa de cada um.
  !!
  !! @param[in]  importState  State de importação do cap
  !! @param[in]  plan         plano da troca (mpas_exchange_plan)
  !! @param[in]  n_fields     campos (os primeiros de VEG_FIELDS_OUT)
  !! @param[out] rc           ESMF_SUCCESS ou o código do erro
  subroutine mpas_veg_import(importState, plan, n_fields, rc)
    type(ESMF_State),      intent(in)  :: importState
    type(exchange_plan_t), intent(in)  :: plan
    integer,               intent(in)  :: n_fields
    integer,               intent(out) :: rc

    real(MPAS_RKIND), allocatable :: discarded(:,:)
    character(len=64) :: range_text
    integer :: k

    allocate(discarded(plan%n_cells, n_fields), source=0.0_MPAS_RKIND)
    call state_get_fields(importState, VEG_FIELDS_OUT(1:n_fields), plan, discarded, rc)
    if (ChkErr(rc, __LINE__, __FILE__)) return
    if (.not. log_debug_enabled() .or. plan%n_cells == 0) return
    do k = 1, n_fields
      write(range_text, '(2(1X,ES15.8))') minval(discarded(:, k)), maxval(discarded(:, k))
      call log_debug(COMP_ATM, 'vegetacao: '//trim(VEG_FIELDS_OUT(k))//' em '// &
        int_to_str(plan%n_cells)//' celulas, min e max:'//trim(range_text))
    end do
  end subroutine mpas_veg_import

  !> @brief Valores do k-ésimo campo sintético: um dos estados de superfície do
  !! MONAN-A, em rodízio; zero se o modelo não o fornece.
  !!
  !! @param[in]  atm_public  estado público do MONAN-A
  !! @param[in]  k           número do campo
  !! @param[out] values      valores nas células próprias
  subroutine sample_member(atm_public, k, values)
    type(mpas_atm_public_type), intent(in)  :: atm_public
    integer,                    intent(in)  :: k
    real(MPAS_RKIND),           intent(out) :: values(:)
    real(MPAS_RKIND), pointer :: member(:)

    select case (mod(k - 1, 4))
    case (0)
      member => atm_public%t2m
    case (1)
      member => atm_public%q2m
    case (2)
      member => atm_public%u10
    case default
      member => atm_public%v10
    end select
    if (associated(member)) then
      values = member(1:size(values))
    else
      values = 0.0_MPAS_RKIND
    end if
  end subroutine sample_member

end module mpas_veg_exchange_mod
