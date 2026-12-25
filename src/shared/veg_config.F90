!> @file veg_config.F90
!! @brief Configuração do componente sintético de vegetação (grupo &nuopc_veg).
!!
!! O componente sintético (posição VEG, src/caps/veg) ocupa no acoplador o
!! lugar que um modelo de dinâmica de vegetação ocuparia: troca campos com a
!! atmosfera e gasta tempo de cálculo, sem mudar a física. Serve para medir
!! o custo de incluir a vegetação antes de o modelo ser escolhido.
!!
!! Chaves de &nuopc_veg (grupo opcional; ausente, a posição fica vazia):
!!   veg_model       'none' (posição vazia) ou 'synth' (componente sintético)
!!   veg_fields_in   campos da atmosfera para a vegetação, 1 a MAX_VEG_FIELDS
!!   veg_fields_out  campos da vegetação para a atmosfera, 1 a MAX_VEG_FIELDS
!!   dt_veg          intervalo entre as trocas [s], múltiplo de dt_coupling;
!!                   0 é o próprio dt_coupling
!!   veg_load        carga de cálculo: iterações por célula da grade do cap a
!!                   cada troca; 0 é sem carga
!!
!! coupler_config lê o arquivo, chama as rotinas daqui e publica o resultado
!! em cfg_veg. Este módulo não usa o ESMF.
!!
!! INPE / CGCT / DIMNT, GT Acoplamento de Modelos.

module veg_config_mod

  use coupler_utils_mod, only : str_lower, int_to_str

  implicit none
  private

  public :: veg_config_t, MAX_VEG_FIELDS
  public :: veg_config_read, veg_config_problem, veg_config_is_active, veg_exchange_due

  integer, parameter :: MAX_VEG_FIELDS = 20   !< campos em cada sentido, no máximo

  !> Valores de &nuopc_veg.
  type :: veg_config_t
    character(len=8) :: model      = 'none'
    integer          :: fields_in  = 6
    integer          :: fields_out = 6
    integer          :: dt_veg     = 0   !< [s]; 0 = dt_coupling
    integer          :: load       = 0   !< iterações por célula e por troca
  end type veg_config_t

contains

  !> @brief Lê &nuopc_veg, a partir dos valores de g na entrada.
  !!
  !! @param[in]    unit  unidade do arquivo aberto
  !! @param[inout] g     valores do grupo
  !! @param[out]   ios   iostat da leitura (negativo: grupo ausente)
  subroutine veg_config_read(unit, g, ios)
    integer,            intent(in)    :: unit
    type(veg_config_t), intent(inout) :: g
    integer,            intent(out)   :: ios

    character(len=16) :: veg_model
    integer           :: veg_fields_in, veg_fields_out, dt_veg, veg_load
    namelist /nuopc_veg/ veg_model, veg_fields_in, veg_fields_out, dt_veg, veg_load

    veg_model = g%model
    veg_fields_in = g%fields_in;  veg_fields_out = g%fields_out
    dt_veg = g%dt_veg;  veg_load = g%load
    rewind(unit); read(unit, nml=nuopc_veg, iostat=ios)
    call str_lower(veg_model)
    ! um nome maior que g%model não pode ser aceito por ter sido cortado
    if (len_trim(veg_model) > len(g%model)) veg_model = '?'
    g = veg_config_t(veg_model, veg_fields_in, veg_fields_out, dt_veg, veg_load)
  end subroutine veg_config_read

  !> @brief Primeira regra de &nuopc_veg violada; vazio se nenhuma. Com
  !! veg_model='none', as demais chaves não são conferidas.
  !!
  !! @param[in] g            valores do grupo
  !! @param[in] dt_coupling  intervalo de acoplamento [s]
  pure function veg_config_problem(g, dt_coupling) result(msg)
    type(veg_config_t), intent(in) :: g
    integer,            intent(in) :: dt_coupling
    character(len=:), allocatable :: msg

    msg = ''
    if (trim(g%model) == 'none') return
    if (trim(g%model) /= 'synth') then
      msg = 'veg_model invalido; use none|synth.'
    else if (min(g%fields_in, g%fields_out) < 1 .or. &
             max(g%fields_in, g%fields_out) > MAX_VEG_FIELDS) then
      msg = 'veg_fields_in e veg_fields_out devem estar entre 1 e '//int_to_str(MAX_VEG_FIELDS)//'.'
    else if (g%dt_veg < 0 .or. mod(g%dt_veg, dt_coupling) /= 0) then
      msg = 'dt_veg deve ser multiplo de dt_coupling (ou 0, o proprio dt_coupling).'
    else if (g%load < 0) then
      msg = 'veg_load nao pode ser negativo.'
    end if
  end function veg_config_problem

  !> @brief A posição da vegetação está ocupada.
  !!
  !! @param[in] g  configuração
  pure logical function veg_config_is_active(g) result(active)
    type(veg_config_t), intent(in) :: g
    active = trim(g%model) /= 'none'
  end function veg_config_is_active

  !> @brief Há troca com a vegetação no instante elapsed_s: o componente está
  !! ligado e o tempo desde o início é múltiplo de dt_veg. Só vale nos
  !! instantes de acoplamento, em que dt_veg=0 dá troca sempre.
  !!
  !! @param[in] g          configuração
  !! @param[in] elapsed_s  tempo simulado desde o início da rodada [s]
  pure logical function veg_exchange_due(g, elapsed_s) result(due)
    type(veg_config_t), intent(in) :: g
    integer,            intent(in) :: elapsed_s

    due = veg_config_is_active(g)
    if (due .and. g%dt_veg > 0) due = mod(elapsed_s, g%dt_veg) == 0
  end function veg_exchange_due

end module veg_config_mod
