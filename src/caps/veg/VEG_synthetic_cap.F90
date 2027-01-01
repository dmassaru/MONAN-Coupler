!> @file VEG_synthetic_cap.F90
!! @brief Cap NUOPC do componente sintético de vegetação (posição VEG).
!!
!! Ocupa o lugar de um modelo de dinâmica de vegetação para medir o custo de
!! acoplá-lo: recebe da atmosfera veg_fields_in campos, gasta veg_load
!! iterações de cálculo por célula (veg_synthetic_load) e devolve
!! veg_fields_out campos, a cada dt_veg segundos (&nuopc_veg, em
!! veg_config.F90). O k-ésimo campo devolvido é a cópia de um dos recebidos,
!! em rodízio, o que permite conferir o caminho de ida e volta. A atmosfera
!! descarta o que recebe (mpas_veg_exchange): a física não muda.
!!
!! A grade é a do cap atmosférico (a de troca), para que o conector tenha o
!! mesmo trabalho que tem hoje entre a atmosfera e o mediador. O componente
!! roda nos PETs da atmosfera, logo depois dela (driver_layout,
!! run_sequences).
!!
!! Regiões do perfil do ESMF: VEG:load (só a carga) e VEG:copy_fields.
!!
!! INPE / CGCT / DIMNT, GT Acoplamento de Modelos.

module veg_synthetic_cap_mod

  use ESMF,  only : ESMF_GridComp, ESMF_GridCompGet, ESMF_GridCompSetEntryPoint, &
                    ESMF_State, ESMF_StateGet, ESMF_Field, ESMF_FieldGet,        &
                    ESMF_Grid, ESMF_Clock, ESMF_ClockGet, ESMF_Time,             &
                    ESMF_TimeInterval, ESMF_TimeIntervalGet, ESMF_VM, ESMF_VMGet, &
                    ESMF_METHOD_INITIALIZE, ESMF_MethodRemove, ESMF_KIND_R8,     &
                    ESMF_SUCCESS,                                                &
                    operator(+), operator(-)
  use NUOPC, only : NUOPC_CompDerive, NUOPC_CompSpecialize, NUOPC_CompSetEntryPoint
  use NUOPC_Model, only : model_routine_SS           => SetServices,          &
                          model_label_DataInitialize => label_DataInitialize, &
                          model_label_Advance        => label_Advance,        &
                          model_label_CheckImport    => label_CheckImport
  use coupler_utils_mod,      only : ChkErr, int_to_str
  use coupler_log_mod,        only : COMP_VEG, log_info
  use coupler_trace_mod,      only : trace_enter, trace_exit
  use coupler_config_mod,     only : cfg_veg, cpl_current_config, &
                                     cfg_exchange_nx, cfg_exchange_ny
  use veg_config_mod,         only : veg_exchange_due
  use cap_common_mod,         only : cap_initialize_p0, cap_advertise, cap_realize_fields, &
                                     cap_fill_export_initial, cap_stamp_export,            &
                                     cap_set_data_complete, cap_put_field, ADVERTISE_DEFAULT
  use cpl_fields_mod,         only : CPL_NAME_LEN
  use cpl_map_mod,            only : cpl_arrivals, cpl_exports
  use cpl_grids_mod,          only : cpl_latlon_grid, ORIGIN_WEST180
  use veg_synthetic_load_mod, only : veg_synthetic_load

  implicit none
  private

  public :: SetServices

  !> Ponto do componente no mapa de acoplamento.
  character(len=*), parameter :: POINT = 'VEG@veg_synth'

contains

  !> @brief Registra as fases do componente no NUOPC.
  !!
  !! @param[inout] gcomp  componente
  !! @param[out]   rc     ESMF_SUCCESS ou o código do erro
  subroutine SetServices(gcomp, rc)
    type(ESMF_GridComp)  :: gcomp
    integer, intent(out) :: rc

    rc = ESMF_SUCCESS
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

  !> @brief IPDv03p1: anuncia os campos que o mapa dá ao componente.
  !!
  !! @param[inout] gcomp        componente
  !! @param[inout] importState  State de importação
  !! @param[inout] exportState  State de exportação
  !! @param[in]    clock        relógio do componente
  !! @param[out]   rc           ESMF_SUCCESS ou o código do erro
  subroutine InitializeAdvertise(gcomp, importState, exportState, clock, rc)
    type(ESMF_GridComp)  :: gcomp
    type(ESMF_State)     :: importState, exportState
    type(ESMF_Clock)     :: clock
    integer, intent(out) :: rc
    character(len=CPL_NAME_LEN), allocatable :: imp(:), exp(:)

    rc = ESMF_SUCCESS
    call field_lists(imp, exp)
    call cap_advertise(importState, imp, ADVERTISE_DEFAULT, rc)
    if (ChkErr(rc, __LINE__, __FILE__)) return
    call cap_advertise(exportState, exp, ADVERTISE_DEFAULT, rc)
    if (ChkErr(rc, __LINE__, __FILE__)) return
    call log_info(COMP_VEG, 'vegetacao sintetica: '//int_to_str(size(imp))//' imp + '// &
      int_to_str(size(exp))//' exp, dt_veg='//int_to_str(cfg_veg%dt_veg)// &
      ' s, veg_load='//int_to_str(cfg_veg%load))
  end subroutine InitializeAdvertise

  !> @brief IPDv03p3: cria a grade, igual à do cap atmosférico, e realiza os campos.
  !!
  !! @param[inout] gcomp        componente
  !! @param[inout] importState  State de importação
  !! @param[inout] exportState  State de exportação
  !! @param[in]    clock        relógio do componente
  !! @param[out]   rc           ESMF_SUCCESS ou o código do erro
  subroutine InitializeRealize(gcomp, importState, exportState, clock, rc)
    type(ESMF_GridComp)  :: gcomp
    type(ESMF_State)     :: importState, exportState
    type(ESMF_Clock)     :: clock
    integer, intent(out) :: rc
    type(ESMF_VM)   :: vm
    type(ESMF_Grid) :: grid
    integer         :: petCount
    character(len=CPL_NAME_LEN), allocatable :: imp(:), exp(:)

    rc = ESMF_SUCCESS
    call ESMF_GridCompGet(gcomp, vm=vm, rc=rc)
    if (ChkErr(rc, __LINE__, __FILE__)) return
    call ESMF_VMGet(vm, petCount=petCount, rc=rc)
    if (ChkErr(rc, __LINE__, __FILE__)) return
    call cpl_latlon_grid('veg_synth', cfg_exchange_nx, cfg_exchange_ny, ORIGIN_WEST180, .false., &
                          petCount, grid, rc)
    if (ChkErr(rc, __LINE__, __FILE__)) return

    call field_lists(imp, exp)
    call cap_realize_fields(importState, grid, imp, size(imp), rc)
    if (ChkErr(rc, __LINE__, __FILE__)) return
    call cap_realize_fields(exportState, grid, exp, size(exp), rc)
    if (ChkErr(rc, __LINE__, __FILE__)) return
  end subroutine InitializeRealize

  !> @brief DataInitialize: exportação zerada, com o carimbo do instante inicial.
  !!
  !! @param[inout] gcomp  componente
  !! @param[out]   rc     ESMF_SUCCESS ou o código do erro
  subroutine InitializeData(gcomp, rc)
    type(ESMF_GridComp)  :: gcomp
    integer, intent(out) :: rc
    type(ESMF_State) :: exportState
    type(ESMF_Clock) :: clock
    type(ESMF_Time)  :: startTime
    character(len=CPL_NAME_LEN) :: no_names(0)
    real(ESMF_KIND_R8) :: no_values(0)

    rc = ESMF_SUCCESS
    call ESMF_GridCompGet(gcomp, exportState=exportState, clock=clock, rc=rc)
    if (ChkErr(rc, __LINE__, __FILE__)) return
    call cap_fill_export_initial(exportState, no_names, no_values, rc)
    if (ChkErr(rc, __LINE__, __FILE__)) return
    call ESMF_ClockGet(clock, startTime=startTime, rc=rc)
    if (ChkErr(rc, __LINE__, __FILE__)) return
    call cap_stamp_export(exportState, startTime, rc)
    if (ChkErr(rc, __LINE__, __FILE__)) return
    call cap_set_data_complete(gcomp, rc)
    if (ChkErr(rc, __LINE__, __FILE__)) return
  end subroutine InitializeData

  !> @brief CheckImport sem verificação de carimbo: a importação vem da
  !! atmosfera, que já avançou o passo, e traz o carimbo do fim dele, enquanto
  !! o relógio do componente ainda marca o início.
  !!
  !! @param[inout] gcomp  componente
  !! @param[out]   rc     ESMF_SUCCESS
  subroutine CheckImportNoop(gcomp, rc)
    type(ESMF_GridComp)  :: gcomp
    integer, intent(out) :: rc
    rc = ESMF_SUCCESS
  end subroutine CheckImportNoop

  !> @brief Advance: se o fim do passo é instante de troca, gasta a carga e
  !! renova a exportação; em qualquer caso, carimba a exportação com o fim do
  !! passo.
  !!
  !! @param[inout] gcomp  componente
  !! @param[out]   rc     ESMF_SUCCESS ou o código do erro
  subroutine ModelAdvance(gcomp, rc)
    type(ESMF_GridComp)  :: gcomp
    integer, intent(out) :: rc
    type(ESMF_State)        :: importState, exportState
    type(ESMF_Clock)        :: clock
    type(ESMF_Time)         :: startTime, currTime
    type(ESMF_TimeInterval) :: timeStep, elapsed
    integer                 :: elapsed_s

    rc = ESMF_SUCCESS
    call ESMF_GridCompGet(gcomp, importState=importState, exportState=exportState, &
      clock=clock, rc=rc)
    if (ChkErr(rc, __LINE__, __FILE__)) return
    call ESMF_ClockGet(clock, startTime=startTime, currTime=currTime, timeStep=timeStep, rc=rc)
    if (ChkErr(rc, __LINE__, __FILE__)) return
    elapsed = currTime + timeStep - startTime
    call ESMF_TimeIntervalGet(elapsed, s=elapsed_s, rc=rc)
    if (ChkErr(rc, __LINE__, __FILE__)) return

    if (veg_exchange_due(cfg_veg, elapsed_s)) then
      call update_export(importState, exportState, rc)
      if (ChkErr(rc, __LINE__, __FILE__)) return
    end if
    call cap_stamp_export(exportState, currTime + timeStep, rc)
    if (ChkErr(rc, __LINE__, __FILE__)) return
  end subroutine ModelAdvance

  !> @brief Gasta a carga sobre o primeiro campo recebido e copia os recebidos,
  !! em rodízio, para os devolvidos. A carga não depende do número de campos.
  !!
  !! @param[in]    importState  State de importação
  !! @param[inout] exportState  State de exportação
  !! @param[out]   rc           ESMF_SUCCESS ou o código do erro
  subroutine update_export(importState, exportState, rc)
    type(ESMF_State), intent(in)    :: importState
    type(ESMF_State), intent(inout) :: exportState
    integer,          intent(out)   :: rc
    character(len=CPL_NAME_LEN), allocatable :: imp(:), exp(:)
    real(ESMF_KIND_R8), pointer     :: received(:,:)
    real(ESMF_KIND_R8), allocatable :: state(:,:)
    integer :: k, source

    rc = ESMF_SUCCESS
    call field_lists(imp, exp)
    call field_pointer(importState, imp(1), received, rc)
    if (ChkErr(rc, __LINE__, __FILE__)) return
    allocate(state(size(received, 1), size(received, 2)))
    call trace_enter(COMP_VEG//':load')
    call veg_synthetic_load(cfg_veg%load, received, state)
    call trace_exit(COMP_VEG//':load')

    call trace_enter(COMP_VEG//':copy_fields')
    do k = 1, size(exp)
      source = mod(k - 1, size(imp)) + 1
      if (source > 1) then
        call field_pointer(importState, imp(source), received, rc)
        if (rc == ESMF_SUCCESS) call cap_put_field(exportState, exp(k), received, 'VEG: campo ', rc)
      else
        call cap_put_field(exportState, exp(k), state, 'VEG: campo ', rc)
      end if
      if (rc /= ESMF_SUCCESS) exit
    end do
    call trace_exit(COMP_VEG//':copy_fields')
    if (ChkErr(rc, __LINE__, __FILE__)) return
  end subroutine update_export

  !> @brief Listas de importação e de exportação do componente, pelo mapa.
  !!
  !! @param[out] imp  campos que chegam da atmosfera
  !! @param[out] exp  campos devolvidos à atmosfera
  subroutine field_lists(imp, exp)
    character(len=CPL_NAME_LEN), allocatable, intent(out) :: imp(:), exp(:)

    call cpl_arrivals(POINT, .true., cpl_current_config(), '', imp)
    call cpl_exports(POINT, cpl_current_config(), '', exp)
  end subroutine field_lists

  !> @brief Dados locais do campo name do State.
  !!
  !! @param[in]  state  State
  !! @param[in]  name   nome do campo
  !! @param[out] data   ponteiro para a porção local
  !! @param[out] rc     ESMF_SUCCESS ou o código do erro
  subroutine field_pointer(state, name, data, rc)
    type(ESMF_State),            intent(in)  :: state
    character(len=*),            intent(in)  :: name
    real(ESMF_KIND_R8), pointer, intent(out) :: data(:,:)
    integer,                     intent(out) :: rc
    type(ESMF_Field) :: field

    nullify(data)
    call ESMF_StateGet(state, itemName=trim(name), field=field, rc=rc)
    if (ChkErr(rc, __LINE__, __FILE__)) return
    call ESMF_FieldGet(field, farrayPtr=data, rc=rc)
    if (ChkErr(rc, __LINE__, __FILE__)) return
  end subroutine field_pointer

end module veg_synthetic_cap_mod
