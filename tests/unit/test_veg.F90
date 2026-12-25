!> @file test_veg.F90
!! @brief Vegetação sintética: configuração, instantes de troca e carga de cálculo.
!!
!! Confere, num só processo e sem ESMF inicializado:
!!
!!   configuracao  &nuopc_veg ausente deixa a posição vazia; com
!!                 veg_model='synth', cpl_current_config leva ao mapa o
!!                 número de campos; cada regra violada é erro fatal e não
!!                 muda os valores; com 'none', as demais chaves não contam
!!   troca         veg_exchange_due nos instantes esperados, com dt_veg 0,
!!                 igual a dt_coupling e múltiplo dele
!!   carga         veg_synthetic_load devolve a entrada com qualquer número
!!                 de iterações, em bits
!!   listas        para cada par de números de campos, as listas do cap da
!!                 vegetação e as do cap atmosférico são os primeiros nomes
!!                 de VEG_FIELDS_IN e de VEG_FIELDS_OUT, na ordem
!!   nomes         cpl_is_synthetic_field só reconhece os nomes sintéticos
!!
!! A troca numa rodada, com o driver e os caps, é conferida por
!! tests/veg/confere-veg.bash.
!!
!! Saída: uma linha PASSOU/FALHOU por caso e, no fim, "TODOS OS TESTES
!! PASSARAM" ou o número de falhas; termina com código 1 se algum falhar.
program test_veg
  use, intrinsic :: iso_fortran_env, only : real64
  use coupler_config_mod,     only : config_read, cfg_veg, cpl_current_config, cpl_config_t
  use veg_config_mod,         only : veg_config_t, MAX_VEG_FIELDS, veg_config_is_active, &
                                     veg_exchange_due
  use veg_synthetic_load_mod, only : veg_synthetic_load
  use cpl_fields_mod,         only : CPL_NAME_LEN, FIELDS, VEG_FIELDS_IN, VEG_FIELDS_OUT, &
                                     cpl_is_synthetic_field
  use cpl_map_mod,            only : cpl_arrivals, cpl_exports, VEG_IN_CONDITIONS, VEG_OUT_CONDITIONS
  implicit none

  character(len=*), parameter :: NML = 'test_veg.nml'
  integer :: nfailures, rc

  nfailures = 0
  call check_config()
  call check_exchange_times()
  call check_load()
  call check_lists()
  call check_names()

  if (nfailures == 0) then
    write(*,'(A)') 'TODOS OS TESTES PASSARAM'
  else
    write(*,'(I0,A)') nfailures, ' teste(s) falharam'
    error stop 1
  end if

contains

  !> @brief Leitura, regras e publicação de &nuopc_veg.
  subroutine check_config()
    type(cpl_config_t) :: c

    call write_nml('')
    call config_read(rc, NML)
    c = cpl_current_config()
    call outcome('configuracao: sem o grupo, posicao vazia e mapa sem campos', &
      rc == 0 .and. .not. veg_config_is_active(cfg_veg) .and. &
      c%veg_fields_in == 0 .and. c%veg_fields_out == 0)

    call write_nml("veg_model='none', veg_fields_in=99, dt_veg=-1")
    call config_read(rc, NML)
    c = cpl_current_config()
    call outcome('configuracao: com none, as demais chaves nao contam', &
      rc == 0 .and. .not. veg_config_is_active(cfg_veg) .and. c%veg_fields_in == 0)

    call write_nml("veg_model='SYNTH', veg_fields_in=3, veg_fields_out=12, dt_veg=7200, veg_load=50")
    call config_read(rc, NML)
    c = cpl_current_config()
    call outcome('configuracao: synth com 3 e 12 campos', &
      rc == 0 .and. veg_config_is_active(cfg_veg) .and. cfg_veg%dt_veg == 7200 .and. &
      cfg_veg%load == 50 .and. c%veg_fields_in == 3 .and. c%veg_fields_out == 12)

    call check_refused("veg_model='outro'", 'modelo desconhecido')
    call check_refused("veg_model='synthetico'", 'nome de modelo maior que o esperado')
    call check_refused("veg_model='synth', veg_fields_in=0", 'nenhum campo de ida')
    call check_refused("veg_model='synth', veg_fields_out=21", 'campos de volta demais')
    call check_refused("veg_model='synth', dt_veg=5400", 'dt_veg que nao e multiplo de dt_coupling')
    call check_refused("veg_model='synth', dt_veg=-3600", 'dt_veg negativo')
    call check_refused("veg_model='synth', veg_load=-1", 'carga negativa')
    call check_refused("veg_modelo='synth'", 'chave desconhecida')
  end subroutine check_config

  !> @brief O grupo com as chaves dadas é recusado e os valores ficam os de
  !! antes (os do caso 'synth com 3 e 12 campos').
  subroutine check_refused(keys, name)
    character(len=*), intent(in) :: keys, name

    call write_nml(keys)
    call config_read(rc, NML)
    call outcome('configuracao: recusado, sem mudar os valores: '//name, &
      rc == 2 .and. trim(cfg_veg%model) == 'synth' .and. cfg_veg%fields_in == 3 .and. &
      cfg_veg%fields_out == 12 .and. cfg_veg%dt_veg == 7200 .and. cfg_veg%load == 50)
  end subroutine check_refused

  !> @brief Instantes de troca numa rodada de 12 passos de 3600 s.
  subroutine check_exchange_times()
    type(veg_config_t) :: g
    integer :: i

    call outcome('troca: nenhuma com a vegetacao desligada', &
      .not. any([(veg_exchange_due(g, i*3600), i = 0, 12)]))
    g%model = 'synth'
    call outcome('troca: dt_veg=0, em todo passo', all([(veg_exchange_due(g, i*3600), i = 0, 12)]))
    g%dt_veg = 3600
    call outcome('troca: dt_veg=dt_coupling, em todo passo', &
      all([(veg_exchange_due(g, i*3600), i = 0, 12)]))
    g%dt_veg = 10800
    call outcome('troca: dt_veg=10800, a cada tres passos', &
      all([((veg_exchange_due(g, i*3600) .eqv. mod(i, 3) == 0), i = 0, 12)]))
  end subroutine check_exchange_times

  !> @brief A carga não muda os valores, em bits.
  subroutine check_load()
    integer, parameter :: LOADS(4) = [0, 1, 10, 5000]
    real(real64) :: input(4,3), output(4,3)
    integer :: k
    logical :: ok

    input = reshape([0.0_real64, 1.0_real64, -1.0_real64, 288.15_real64, 0.1_real64, -7.3_real64, &
                     1.0e-30_real64, 101325.0_real64, 1.0e20_real64, 0.012_real64, 299.9_real64,  &
                     -0.0_real64], [4, 3])
    ok = .true.
    do k = 1, size(LOADS)
      output = -999.0_real64
      call veg_synthetic_load(LOADS(k), input, output)
      ok = ok .and. all(output == input)
    end do
    call outcome('carga: saida igual a entrada com 0, 1, 10 e 5000 iteracoes', ok)
  end subroutine check_load

  !> @brief Listas de campos dos dois lados do conector, para cada par de contagens.
  subroutine check_lists()
    type(cpl_config_t) :: c
    character(len=CPL_NAME_LEN), allocatable :: names(:)
    integer :: n_in, n_out
    logical :: ok_veg, ok_atm

    ok_veg = .true.; ok_atm = .true.
    do n_in = 1, MAX_VEG_FIELDS
      do n_out = 1, MAX_VEG_FIELDS
        c%veg_fields_in = n_in
        c%veg_fields_out = n_out
        call cpl_arrivals('VEG@veg_synth', .true., c, '', names)
        ok_veg = ok_veg .and. same(names, VEG_FIELDS_IN(1:n_in))
        call cpl_exports('VEG@veg_synth', c, '', names)
        ok_veg = ok_veg .and. same(names, VEG_FIELDS_OUT(1:n_out))
        call cpl_exports('ATM@atm_cap', c, '', names)
        ok_atm = ok_atm .and. same(pack(names, cpl_is_synthetic_field(names)), VEG_FIELDS_IN(1:n_in))
        call cpl_arrivals('ATM@atm_cap', .true., c, '', names)
        ok_atm = ok_atm .and. same(pack(names, cpl_is_synthetic_field(names)), VEG_FIELDS_OUT(1:n_out))
      end do
    end do
    call outcome('listas: cap da vegetacao, 400 pares de contagens', ok_veg)
    call outcome('listas: campos sinteticos do cap atmosferico, 400 pares', ok_atm)
    call outcome('listas: um nome e uma condicao por campo', &
      size(VEG_FIELDS_IN) == MAX_VEG_FIELDS .and. size(VEG_FIELDS_OUT) == MAX_VEG_FIELDS .and. &
      size(VEG_IN_CONDITIONS) == MAX_VEG_FIELDS .and. size(VEG_OUT_CONDITIONS) == MAX_VEG_FIELDS)
  end subroutine check_lists

  !> @brief Só os nomes de VEG_FIELDS_* são sintéticos, entre os do dicionário.
  subroutine check_names()
    call outcome('nomes: 40 campos sinteticos no dicionario', &
      count(cpl_is_synthetic_field(FIELDS%name)) == 2*MAX_VEG_FIELDS)
    call outcome('nomes: campos reais e vazio nao sao sinteticos', &
      .not. any(cpl_is_synthetic_field([character(len=CPL_NAME_LEN) :: 'So_t', 'Sa_u10m_mpas', ''])))
  end subroutine check_names

  !> @brief Duas listas de nomes iguais.
  logical function same(a, b)
    character(len=*), intent(in) :: a(:), b(:)
    same = size(a) == size(b)
    if (same) same = all(a == b)
  end function same

  !> @brief nuopc.input do teste: grupos obrigatórios vazios, dt_coupling de
  !! 3600 s e &nuopc_veg com as chaves dadas (vazio: sem o grupo).
  subroutine write_nml(keys)
    character(len=*), intent(in) :: keys
    integer :: u

    open(newunit=u, file=NML, status='replace', action='write')
    write(u,'(A)') '&nuopc_driver dt_coupling=3600 /'
    write(u,'(A)') '&nuopc_atm /'
    write(u,'(A)') '&nuopc_netcdf /'
    write(u,'(A)') '&nuopc_atm_bnd /'
    write(u,'(A)') '&nuopc_docn /'
    write(u,'(A)') '&nuopc_ocn /'
    write(u,'(A)') '&nuopc_mode /'
    write(u,'(A)') '&nuopc_petlayout /'
    if (len(keys) > 0) write(u,'(3A)') '&nuopc_veg ', keys, ' /'
    close(u)
  end subroutine write_nml

  !> @brief Escreve PASSOU ou FALHOU para o caso e conta as falhas.
  subroutine outcome(name, ok)
    character(len=*), intent(in) :: name
    logical,          intent(in) :: ok
    if (ok) then
      write(*,'(2A)') 'PASSOU  ', name
    else
      write(*,'(2A)') 'FALHOU  ', name
      nfailures = nfailures + 1
    end if
  end subroutine outcome

end program test_veg
