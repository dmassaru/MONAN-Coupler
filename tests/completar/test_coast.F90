!> @file test_coast.F90
!! @brief Fluxos para o oceano nas células costeiras, com valor esperado.
!!
!! Monta o mediador como test_fill.F90 e dá a cada fluxo um valor constante
!! na malha de fluxo. O mediador o zera nas caixas de terra; depois da
!! exportação, toda célula do oceano com alguma caixa de mar tem de receber o
!! valor constante, qualquer que seja o método da rota atm2ocn:
!!   argumento 1  método: conserve (com nearest_stod de reserva) ou nearest_stod
!!   argumento 2  resolução da grade de troca [grau]
!! Com conserve, o teste exige que haja células com mar e terra; com
!! nearest_stod, que não haja nenhuma. Sa_pslv, que não é zerada em terra,
!! tem de chegar constante em todas as células.
program test_coast
  use ESMF
  use NUOPC,              only : NUOPC_Advertise, NUOPC_FieldDictionarySetAutoAdd
  use coupler_config_mod, only : config_read, cpl_current_config, cfg_exchange_nx, cfg_exchange_ny
  use mom6_supergrid_mod, only : mom6_supergrid_dims
  use med_cap_types_mod,  only : MED_InternalState, MED_KEYS, MED_FIELDS, F_TAUX, F_SNOW, F_PSLV
  use cpl_fields_mod,     only : CPL_NAME_LEN
  use cpl_map_mod,        only : cpl_arrivals
  use med_init_mod,       only : create_atm_grid, create_ocn_grid, realize_component_fields, &
                                 create_internal_fields
  use med_exchange_mod,   only : prepare_start, go_to_flux_grid, deliver
  implicit none

  integer, parameter :: R8 = ESMF_KIND_R8
  type(MED_InternalState), pointer :: is
  type(ESMF_VM)    :: vm
  type(ESMF_State) :: imp, exp
  type(ESMF_Field) :: f
  type(ESMF_Clock) :: test_clock
  type(ESMF_Time)  :: t0, stamp
  type(ESMF_TimeInterval) :: dt
  character(len=16) :: method, res
  character(len=CPL_NAME_LEN), allocatable :: advertised(:)
  real(R8), pointer :: p(:,:), frac(:,:)
  integer :: rc, pet, pets, nx, ny, k, n_mixed(1), total(1), bad(1), bad_total(1)

  call ESMF_Initialize(defaultCalKind=ESMF_CALKIND_GREGORIAN, defaultLogFileName='teste_costa', &
                       logkindflag=ESMF_LOGKIND_MULTI, rc=rc)
  call ESMF_VMGetGlobal(vm, rc=rc)
  call ESMF_VMGet(vm, localPet=pet, petCount=pets, rc=rc)
  call get_command_argument(1, method)
  call get_command_argument(2, res)
  if (pet == 0) call write_nml('costa.nml')
  call ESMF_VMBarrier(vm, rc=rc)
  call config_read(rc, 'costa.nml'); call need(rc, 'config_read')

  allocate(is)
  rc = ESMF_SUCCESS
  call create_atm_grid(pets, cfg_exchange_nx, cfg_exchange_ny, is%atm_grid, rc); call need(rc, 'create_atm_grid')
  call mom6_supergrid_dims('hgrid.nc', nx, ny, rc); call need(rc, 'supergrid')
  call create_ocn_grid(pets, nx, ny, is%ocn_grid, rc); call need(rc, 'create_ocn_grid')
  imp = ESMF_StateCreate(name='importacao', rc=rc)
  exp = ESMF_StateCreate(name='exportacao', rc=rc)
  call NUOPC_FieldDictionarySetAutoAdd(.true., rc=rc)
  call cpl_arrivals('MED', .true., cpl_current_config(), MED_KEYS, advertised)
  do k = 1, size(advertised)
    call NUOPC_Advertise(imp, StandardName=trim(advertised(k)), rc=rc); call need(rc, 'importacao')
  end do
  call cpl_arrivals('MED@ocn_med', .false., cpl_current_config(), '', advertised)
  do k = 1, size(advertised)
    call NUOPC_Advertise(exp, StandardName=trim(advertised(k)), rc=rc); call need(rc, 'exportacao')
  end do
  call realize_component_fields(is, imp, exp, is%atm_grid, is%ocn_grid, rc); call need(rc, 'realize')
  call create_internal_fields(is, is%atm_grid, rc); call need(rc, 'create_internal_fields')

  call fill_import()
  call ESMF_StateGet(exp, itemName='Foxx_taux', field=f, rc=rc)
  call prepare_start(is, imp, exp, f, rc); call need(rc, 'prepare_start')
  call ESMF_TimeSet(t0, yy=2026, mm=3, dd=29, h=0, rc=rc)
  call ESMF_TimeIntervalSet(dt, h=1, rc=rc)
  test_clock = ESMF_ClockCreate(timeStep=dt, startTime=t0, name='relogio', rc=rc)
  call go_to_flux_grid(is, imp, test_clock, rc); call need(rc, 'go_to_flux_grid')
  do k = F_TAUX, F_PSLV
    call ESMF_FieldGet(is%fields(k)%field, farrayPtr=p, rc=rc); call need(rc, 'fluxo')
    p = expected(k)
  end do
  stamp = t0 + dt
  call deliver(is, imp, exp, test_clock, stamp, rc); call need(rc, 'deliver')

  call ESMF_FieldGet(is%ocn%sea_frac, farrayPtr=frac, rc=rc); call need(rc, 'sea_frac')
  n_mixed = count(frac > 1.0e-6_R8 .and. frac < 1.0_R8 - 1.0e-6_R8)
  bad = 0
  do k = F_TAUX, F_PSLV
    call ESMF_StateGet(exp, itemName=trim(MED_FIELDS(k)%name), field=f, rc=rc)
    call ESMF_FieldGet(f, farrayPtr=p, rc=rc); call need(rc, 'exportState')
    bad = bad + count((k == F_PSLV .or. frac > 1.0e-6_R8) .and. &
                      abs(p - expected(k)) > 1.0e-9_R8 * abs(expected(k)))
    bad = bad + count(k <= F_SNOW .and. frac <= 0.0_R8 .and. abs(p) > 0.0_R8)
  end do
  call ESMF_VMAllReduce(vm, n_mixed, total, 1, ESMF_REDUCE_SUM, rc=rc)
  call ESMF_VMAllReduce(vm, bad, bad_total, 1, ESMF_REDUCE_SUM, rc=rc)
  if (pet == 0) then
    print '(A,I0,A,I0,A)', 'celulas com mar e terra: ', total(1), '; valores errados: ', bad_total(1), ''
    if (bad_total(1) == 0 .and. (total(1) > 0 .eqv. method == 'conserve')) print '(A)', 'COSTA OK'
  end if
  call ESMF_Finalize(rc=rc)

contains

  subroutine need(rc, what)
    integer,          intent(in) :: rc
    character(len=*), intent(in) :: what
    if (rc /= ESMF_SUCCESS) then
      print '(2A)', 'ERRO: ', what
      error stop 1
    end if
  end subroutine need

  !> Valor constante do campo k de MED_FIELDS na malha de fluxo.
  pure real(R8) function expected(k)
    integer, intent(in) :: k
    expected = -3.7_R8 + real(k, R8)
  end function expected

  subroutine write_nml(nml_file)
    character(len=*), intent(in) :: nml_file
    integer :: u
    open(newunit=u, file=nml_file, status='replace', action='write')
    write(u,'(A)') '&nuopc_mode', '  use_docn = .false.', '/', &
                   '&nuopc_atm', '  exchange_res_deg = '//trim(res), '/', &
                   '&nuopc_ocn', "  mesh_ocn = 'hgrid.nc'", '/', &
                   '&nuopc_petlayout', '  use_sis2_dynamic = .true.', '/', &
                   '&nuopc_regrid', "  regrid_route(1) = 'atm2ocn'"
    if (method == 'conserve') then
      write(u,'(A)') "  regrid_methods(1) = 'conserve,nearest_stod'", '/'
    else
      write(u,'(A)') "  regrid_methods(1) = 'nearest_stod'", '/'
    end if
    close(u)
  end subroutine write_nml

  !> Oceano uniforme, com blocos de terra de 5 x 4 células na máscara.
  subroutine fill_import()
    real(R8), pointer :: q(:,:)
    integer :: i, j, n
    character(len=CPL_NAME_LEN), parameter :: names(*) = [character(len=CPL_NAME_LEN) :: &
      'So_t', 'So_u', 'So_v', 'So_omask', 'Si_ifrac_sis2', 'Si_avsdr_sis2', 'Si_avsdf_sis2', &
      'Si_anidr_sis2', 'Si_anidf_sis2', 'Si_t_sis2']
    real(R8), parameter :: values(*) = [290.0_R8, 0.0_R8, 0.0_R8, 1.0_R8, 0.0_R8, 0.5_R8, 0.5_R8, &
      0.5_R8, 0.5_R8, 270.0_R8]

    do n = 1, size(names)
      call ESMF_StateGet(imp, itemName=trim(names(n)), field=f, rc=rc); call need(rc, names(n))
      call ESMF_FieldGet(f, farrayPtr=q, rc=rc); call need(rc, names(n))
      q = values(n)
      if (names(n) /= 'So_omask') cycle
      do j = lbound(q, 2), ubound(q, 2)
        do i = lbound(q, 1), ubound(q, 1)
          if (mod(i / 5, 3) == 0 .and. mod(j / 4, 2) == 0) q(i,j) = 0.0_R8
        end do
      end do
    end do
  end subroutine fill_import

end program test_coast
