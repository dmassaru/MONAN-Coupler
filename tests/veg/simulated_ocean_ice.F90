!> @file simulated_ocean_ice.F90
!! @brief Oceano e gelo simulados para o teste da vegetação sintética (tests/veg).
!!
!! Dois caps com os nomes dos módulos dos caps do MOM6 e do SIS2, ligados no
!! lugar deles: anunciam o que o mapa de acoplamento manda para o componente,
!! realizam os campos na grade tripolar lida do supergrid (mesh_ocn) e
!! exportam valores constantes. O driver e o mediador são os do acoplador.

!> Fases dos dois caps; o ponto do mapa, guardado no nome do componente
!! (OCN ou ICE), é o que os distingue.
module simulated_cap_mod

  use ESMF
  use NUOPC, only : NUOPC_CompDerive, NUOPC_CompSpecialize, NUOPC_CompSetEntryPoint
  use NUOPC_Model, only : model_routine_SS           => SetServices,          &
                          model_label_DataInitialize => label_DataInitialize, &
                          model_label_Advance        => label_Advance,        &
                          model_label_CheckImport    => label_CheckImport
  use coupler_utils_mod,  only : ChkErr
  use coupler_config_mod, only : cpl_current_config, cfg_mom6_mesh_ocn
  use cap_common_mod,     only : cap_initialize_p0, cap_advertise, cap_realize_fields, &
                                 cap_fill_export_initial, cap_stamp_export,            &
                                 cap_set_data_complete, ADVERTISE_DEFAULT
  use cpl_fields_mod,     only : CPL_NAME_LEN
  use cpl_map_mod,        only : cpl_arrivals, cpl_exports
  use cpl_grids_mod,      only : cpl_tripolar_grid
  use mom6_supergrid_mod, only : mom6_supergrid_dims

  implicit none
  private

  public :: SetServices

  !> Valores exportados; os campos fora da lista ficam com zero.
  character(len=CPL_NAME_LEN), parameter :: NAMES(8) = [character(len=CPL_NAME_LEN) ::  &
    'So_t', 'So_omask', 'Si_ifrac_sis2', 'Si_t_sis2', 'Si_avsdr_sis2', 'Si_avsdf_sis2', &
    'Si_anidr_sis2', 'Si_anidf_sis2']
  real(ESMF_KIND_R8), parameter :: VALUES(8) =                                          &
    [290.0_ESMF_KIND_R8, 1.0_ESMF_KIND_R8, 0.1_ESMF_KIND_R8, 265.0_ESMF_KIND_R8,        &
     0.8_ESMF_KIND_R8, 0.8_ESMF_KIND_R8, 0.6_ESMF_KIND_R8, 0.6_ESMF_KIND_R8]

contains

  !> @brief Registra as fases do cap.
  subroutine SetServices(gcomp, rc)
    type(ESMF_GridComp)  :: gcomp
    integer, intent(out) :: rc

    call NUOPC_CompDerive(gcomp, model_routine_SS, rc=rc)
    if (ChkErr(rc, __LINE__, __FILE__)) return
    call ESMF_GridCompSetEntryPoint(gcomp, ESMF_METHOD_INITIALIZE, &
      userRoutine=cap_initialize_p0, phase=0, rc=rc)
    if (ChkErr(rc, __LINE__, __FILE__)) return
    call NUOPC_CompSetEntryPoint(gcomp, ESMF_METHOD_INITIALIZE, &
      phaseLabelList=(/"IPDv03p1"/), userRoutine=InitializeAdvertise, rc=rc)
    if (ChkErr(rc, __LINE__, __FILE__)) return
    call NUOPC_CompSetEntryPoint(gcomp, ESMF_METHOD_INITIALIZE, &
      phaseLabelList=(/"IPDv03p3"/), userRoutine=InitializeRealize, rc=rc)
    if (ChkErr(rc, __LINE__, __FILE__)) return
    call NUOPC_CompSpecialize(gcomp, specLabel=model_label_DataInitialize, &
      specRoutine=InitializeData, rc=rc)
    if (ChkErr(rc, __LINE__, __FILE__)) return
    call NUOPC_CompSpecialize(gcomp, specLabel=model_label_Advance, &
      specRoutine=ModelAdvance, rc=rc)
    if (ChkErr(rc, __LINE__, __FILE__)) return
    call ESMF_MethodRemove(gcomp, label=model_label_CheckImport, rc=rc)
    if (ChkErr(rc, __LINE__, __FILE__)) return
    call NUOPC_CompSpecialize(gcomp, specLabel=model_label_CheckImport, &
      specRoutine=CheckImportNoop, rc=rc)
    if (ChkErr(rc, __LINE__, __FILE__)) return
  end subroutine SetServices

  !> @brief Listas de importação e de exportação do componente (nome OCN ou ICE).
  subroutine field_lists(gcomp, imp, exp, rc)
    type(ESMF_GridComp),                      intent(in)  :: gcomp
    character(len=CPL_NAME_LEN), allocatable, intent(out) :: imp(:), exp(:)
    integer,                                  intent(out) :: rc
    character(len=ESMF_MAXSTR) :: label

    call ESMF_GridCompGet(gcomp, name=label, rc=rc)
    if (ChkErr(rc, __LINE__, __FILE__)) return
    call cpl_arrivals(trim(label), .true., cpl_current_config(), 'ocn_model,ice_model', imp)
    call cpl_exports(trim(label), cpl_current_config(), 'ocn_model,ice_model', exp)
  end subroutine field_lists

  !> @brief Anuncia os campos do mapa.
  subroutine InitializeAdvertise(gcomp, importState, exportState, clock, rc)
    type(ESMF_GridComp)  :: gcomp
    type(ESMF_State)     :: importState, exportState
    type(ESMF_Clock)     :: clock
    integer, intent(out) :: rc
    character(len=CPL_NAME_LEN), allocatable :: imp(:), exp(:)

    call field_lists(gcomp, imp, exp, rc)
    if (ChkErr(rc, __LINE__, __FILE__)) return
    call cap_advertise(importState, imp, ADVERTISE_DEFAULT, rc)
    if (ChkErr(rc, __LINE__, __FILE__)) return
    call cap_advertise(exportState, exp, ADVERTISE_DEFAULT, rc)
    if (ChkErr(rc, __LINE__, __FILE__)) return
  end subroutine InitializeAdvertise

  !> @brief Realiza os campos na grade do supergrid.
  subroutine InitializeRealize(gcomp, importState, exportState, clock, rc)
    type(ESMF_GridComp)  :: gcomp
    type(ESMF_State)     :: importState, exportState
    type(ESMF_Clock)     :: clock
    integer, intent(out) :: rc
    type(ESMF_Grid) :: grid
    integer         :: petCount, nx, ny
    character(len=CPL_NAME_LEN), allocatable :: imp(:), exp(:)

    call field_lists(gcomp, imp, exp, rc)
    if (ChkErr(rc, __LINE__, __FILE__)) return
    call ESMF_GridCompGet(gcomp, petCount=petCount, rc=rc)
    if (ChkErr(rc, __LINE__, __FILE__)) return
    call mom6_supergrid_dims(trim(cfg_mom6_mesh_ocn), nx, ny, rc)
    if (ChkErr(rc, __LINE__, __FILE__)) return
    call cpl_tripolar_grid('simulada', cfg_mom6_mesh_ocn, nx, ny, petCount, .false., grid, rc)
    if (ChkErr(rc, __LINE__, __FILE__)) return
    call cap_realize_fields(importState, grid, imp, size(imp), rc)
    if (ChkErr(rc, __LINE__, __FILE__)) return
    call cap_realize_fields(exportState, grid, exp, size(exp), rc)
    if (ChkErr(rc, __LINE__, __FILE__)) return
  end subroutine InitializeRealize

  !> @brief Preenche a exportação com os valores constantes.
  subroutine InitializeData(gcomp, rc)
    type(ESMF_GridComp)  :: gcomp
    integer, intent(out) :: rc
    type(ESMF_State) :: exportState
    type(ESMF_Clock) :: clock
    type(ESMF_Time)  :: startTime

    call ESMF_GridCompGet(gcomp, exportState=exportState, clock=clock, rc=rc)
    if (ChkErr(rc, __LINE__, __FILE__)) return
    call cap_fill_export_initial(exportState, NAMES, VALUES, rc)
    if (ChkErr(rc, __LINE__, __FILE__)) return
    call ESMF_ClockGet(clock, startTime=startTime, rc=rc)
    if (ChkErr(rc, __LINE__, __FILE__)) return
    call cap_stamp_export(exportState, startTime, rc)
    if (ChkErr(rc, __LINE__, __FILE__)) return
    call cap_set_data_complete(gcomp, rc)
    if (ChkErr(rc, __LINE__, __FILE__)) return
  end subroutine InitializeData

  !> @brief Aceita qualquer carimbo na importação, como os caps do MOM6 e do SIS2.
  subroutine CheckImportNoop(gcomp, rc)
    type(ESMF_GridComp)  :: gcomp
    integer, intent(out) :: rc
    rc = ESMF_SUCCESS
  end subroutine CheckImportNoop

  !> @brief Só avança o carimbo da exportação.
  subroutine ModelAdvance(gcomp, rc)
    type(ESMF_GridComp)  :: gcomp
    integer, intent(out) :: rc
    type(ESMF_State)        :: exportState
    type(ESMF_Clock)        :: clock
    type(ESMF_Time)         :: currTime
    type(ESMF_TimeInterval) :: timeStep

    call ESMF_GridCompGet(gcomp, exportState=exportState, clock=clock, rc=rc)
    if (ChkErr(rc, __LINE__, __FILE__)) return
    call ESMF_ClockGet(clock, currTime=currTime, timeStep=timeStep, rc=rc)
    if (ChkErr(rc, __LINE__, __FILE__)) return
    call cap_stamp_export(exportState, currTime + timeStep, rc)
    if (ChkErr(rc, __LINE__, __FILE__)) return
  end subroutine ModelAdvance

end module simulated_cap_mod

!> Cap simulado no lugar de MOM_cap_MONAN_mod. A rotina é própria, e não uma
!! reexportação, para ter o símbolo que o driver compilado procura.
module MOM_cap_MONAN_mod
  use ESMF, only : ESMF_GridComp
  use simulated_cap_mod, only : simulated_SetServices => SetServices
  implicit none
  private
  public :: SetServices
contains
  subroutine SetServices(gcomp, rc)
    type(ESMF_GridComp)  :: gcomp
    integer, intent(out) :: rc
    call simulated_SetServices(gcomp, rc)
  end subroutine SetServices
end module MOM_cap_MONAN_mod

!> Cap simulado no lugar de sis_cap_MONAN_mod. A rotina é própria, e não uma
!! reexportação, para ter o símbolo que o driver compilado procura.
module sis_cap_MONAN_mod
  use ESMF, only : ESMF_GridComp
  use simulated_cap_mod, only : simulated_SetServices => SetServices
  implicit none
  private
  public :: SetServices
contains
  subroutine SetServices(gcomp, rc)
    type(ESMF_GridComp)  :: gcomp
    integer, intent(out) :: rc
    call simulated_SetServices(gcomp, rc)
  end subroutine SetServices
end module sis_cap_MONAN_mod
