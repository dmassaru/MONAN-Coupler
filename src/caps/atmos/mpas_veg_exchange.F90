!> @file mpas_veg_exchange.F90
!! @brief Troca do MONAN-A com a vegetação sintética (&nuopc_veg).
!!
!! Os campos sintéticos passam pelo mesmo caminho dos campos reais do cap
!! atmosférico, para que o custo medido seja o do acoplador:
!!   ida    das células à grade do cap por state_set_field_1d (média por
!!          caixa, com as comunicações de map_cells_to_regular_grid);
!!   volta  da grade do cap às células por state_get_field_1d (campo reunido
!!          no PET 0 e difundido a todos os PETs).
!! Na ida, cada campo leva um membro de atm_public, só lido. Na volta, os
!! valores ficam num arranjo local, que é descartado: nada chega ao contorno
!! do modelo (atm_bnd), e a física não muda com a vegetação ligada.
!!
!! INPE / CGCT / DIMNT, GT Acoplamento de Modelos.

module mpas_veg_exchange_mod

  use ESMF,               only : ESMF_State, ESMF_SUCCESS
  use mpas_atm_types_mod, only : mpas_atm_public_type, MPAS_RKIND
  use mpas_adapter_mod,   only : state_get_field_1d, state_set_field_1d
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
  !! @param[in]    n_fields     campos (os primeiros de VEG_FIELDS_IN)
  !! @param[inout] exportState  State de exportação do cap
  !! @param[out]   rc           ESMF_SUCCESS ou o código do erro
  subroutine mpas_veg_export(atm_public, n_fields, exportState, rc)
    type(mpas_atm_public_type), intent(in)    :: atm_public
    integer,                    intent(in)    :: n_fields
    type(ESMF_State),           intent(inout) :: exportState
    integer,                    intent(out)   :: rc

    real(MPAS_RKIND), allocatable :: values(:)
    integer :: k, n

    rc = ESMF_SUCCESS
    n = owned_cells(atm_public)
    allocate(values(n))
    do k = 1, n_fields
      call sample_member(atm_public, k, values)
      call state_set_field_1d(exportState, trim(VEG_FIELDS_IN(k)), n, values, rc, &
                              atm_public%lonCell, atm_public%latCell)
      if (ChkErr(rc, __LINE__, __FILE__)) return
    end do
  end subroutine mpas_veg_export

  !> @brief Traz n_fields campos sintéticos do importState às células e os
  !! descarta. Com log_level='debug', registra a faixa de cada um.
  !!
  !! @param[in]  importState  State de importação do cap
  !! @param[in]  n_fields     campos (os primeiros de VEG_FIELDS_OUT)
  !! @param[in]  atm_public   estado público do MONAN-A (células e coordenadas)
  !! @param[out] rc           ESMF_SUCCESS ou o código do erro
  subroutine mpas_veg_import(importState, n_fields, atm_public, rc)
    type(ESMF_State),           intent(in)  :: importState
    integer,                    intent(in)  :: n_fields
    type(mpas_atm_public_type), intent(in)  :: atm_public
    integer,                    intent(out) :: rc

    real(MPAS_RKIND), allocatable :: discarded(:)
    character(len=64) :: range_text
    integer :: k, n

    rc = ESMF_SUCCESS
    n = owned_cells(atm_public)
    allocate(discarded(n))
    do k = 1, n_fields
      discarded = 0.0_MPAS_RKIND
      call state_get_field_1d(importState, trim(VEG_FIELDS_OUT(k)), n, discarded, rc, &
                              atm_public%lonCell, atm_public%latCell)
      if (ChkErr(rc, __LINE__, __FILE__)) return
      if (log_debug_enabled() .and. n > 0) then
        write(range_text, '(2(1X,ES15.8))') minval(discarded), maxval(discarded)
        call log_debug(COMP_ATM, 'vegetacao: '//trim(VEG_FIELDS_OUT(k))//' em '// &
          int_to_str(n)//' celulas, min e max:'//trim(range_text))
      end if
    end do
  end subroutine mpas_veg_import

  !> @brief Células próprias do PET, sem halo (todas, se o modelo não as informa).
  !!
  !! @param[in] atm_public  estado público do MONAN-A
  pure integer function owned_cells(atm_public) result(n)
    type(mpas_atm_public_type), intent(in) :: atm_public
    n = merge(atm_public%nCellsSolve, atm_public%nCells, atm_public%nCellsSolve > 0)
  end function owned_cells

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
