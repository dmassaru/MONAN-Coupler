!> @file test_exchange_grid.F90
!! @brief Testes com valor esperado da grade de troca configurável.
!!
!!   config_read            exchange_res_deg (&nuopc_atm) dá o tamanho da grade:
!!                          1 grau sem a chave, 720 x 360 com 0.5; um valor
!!                          inválido é recusado e não muda o tamanho
!!   bin_cells_local        numa grade de 0,5 grau, cada célula cai na caixa
!!                          certa
!!   fill_from_nearest_box  cada caixa vazia recebe a média das caixas com
!!                          célula à menor distância. O valor esperado vem de
!!                          uma busca direta em toda a grade, com a distância
!!                          calculada por vetores no espaço (search, abaixo), e
!!                          não pelas tabelas da rotina; há buracos isolados,
!!                          faixas vazias, polos e a costura da longitude
!!
!! Saída: uma linha PASSOU/FALHOU por caso e, no fim, "TODOS OS TESTES
!! PASSARAM" ou o número de falhas; termina com código 1 se algum falhar.
program test_exchange_grid
  use ESMF, only: ESMF_KIND_R8
  use coupler_config_mod, only: config_read, cfg_exchange_nx, cfg_exchange_ny
  use mpas_atm_types_mod, only: MPAS_RKIND
  use mpas_cell_binning_mod, only: bin_cells_local
  use mpas_nearest_fill_mod, only: fill_from_nearest_box
  implicit none

  integer, parameter :: R8 = ESMF_KIND_R8
  real(R8), parameter :: PI = acos(-1.0_R8)
  integer :: nfailures

  nfailures = 0
  call test_config_key()
  call test_bin_half_degree()
  call test_fill_simple()
  call test_fill_against_search(0.45_R8, 'metade das caixas vazias')
  call test_fill_against_search(0.985_R8, 'quase todas as caixas vazias')

  if (nfailures == 0) then
    write(*, '(A)') 'TODOS OS TESTES PASSARAM'
  else
    write(*, '(I0, A)') nfailures, ' TESTE(S) FALHARAM'
    error stop 1
  end if

contains

  !> Tamanho da grade lido de exchange_res_deg.
  subroutine test_config_key()
    call read_key('', 0, 360, 'chave ausente: 360 x 180')
    call read_key('exchange_res_deg = 0.5', 0, 720, '0.5: 720 x 360')
    call read_key('exchange_res_deg = 0.7', 2, 720, '0.7: recusado, tamanho mantido')
    call read_key('exchange_res_deg = 0.1', 2, 720, '0.1: recusado, tamanho mantido')
    call read_key('exchange_res_deg = 0.0', 2, 720, '0.0: recusado, tamanho mantido')
    call read_key('exchange_res_deg = 2.0', 2, 720, '2.0: recusado, tamanho mantido')
    call read_key('exchange_res_deg = 0.666667', 0, 540, '0.666667: 540 x 270')
    call read_key('exchange_res_deg = 0.25', 0, 1440, '0.25: 1440 x 720')
    call read_key('exchange_res_deg = 1.0', 0, 360, '1.0: 360 x 180')
  end subroutine test_config_key

  !> Lê um nuopc.input com a chave dada e confere o retorno e o tamanho.
  subroutine read_key(key, expected_rc, expected_nx, name)
    character(len=*), intent(in) :: key, name
    integer,          intent(in) :: expected_rc, expected_nx
    integer :: rc, u

    open(newunit=u, file='exchange_grid.nml', status='replace', action='write')
    write(u, '(3A)') '&nuopc_atm ', key, ' /'
    close(u)
    call config_read(rc, 'exchange_grid.nml')
    call check('config: '//name, rc == expected_rc .and. cfg_exchange_nx == expected_nx &
               .and. cfg_exchange_ny == expected_nx / 2)
  end subroutine read_key

  !> Células em caixas conhecidas da grade de 0,5 grau.
  subroutine test_bin_half_degree()
    real(R8) :: total(720, 360), cont(720, 360)
    real(MPAS_RKIND) :: lon(4), lat(4), val(4)

    lon = real([0.25_R8, 0.75_R8, -0.25_R8, 180.1_R8] * PI / 180.0_R8, MPAS_RKIND)
    lat = real([0.25_R8, 0.25_R8, 10.6_R8, 90.0_R8] * PI / 180.0_R8, MPAS_RKIND)
    val = [1.0_MPAS_RKIND, 2.0_MPAS_RKIND, 3.0_MPAS_RKIND, 4.0_MPAS_RKIND]
    call bin_cells_local(4, lon, lat, val, total, cont)
    call check('bin 0,5: 0,25 e 0,75 grau em caixas vizinhas', &
               same(total(1, 181), 1.0_R8) .and. same(total(2, 181), 2.0_R8))
    call check('bin 0,5: longitude -0,25 na caixa 720', same(total(720, 202), 3.0_R8))
    call check('bin 0,5: polo na linha 360', same(total(361, 360), 4.0_R8))
    call check('bin 0,5: quatro células', same(sum(cont), 4.0_R8))
  end subroutine test_bin_half_degree

  !> Casos à mão: empate, caixa sem empate, costura e grade vazia.
  subroutine test_fill_simple()
    integer, parameter :: NX = 72, NY = 36
    real(R8) :: buf(NX, NY), cont(NX, NY)
    integer :: n_pre, n_post

    buf = 0.0_R8;  cont = 0.0_R8
    call fill_from_nearest_box(buf, cont, n_pre, n_post)
    call check('fill: grade vazia não muda', n_post == NX * NY .and. same(maxval(abs(buf)), 0.0_R8))

    ! linha 19 (junto ao equador): 1 na coluna 72, 5 na coluna 2, 9 na coluna 10
    buf(NX, 19) = 1.0_R8;  cont(NX, 19) = 1.0_R8
    buf(2, 19)   = 5.0_R8;  cont(2, 19)   = 2.0_R8
    buf(10, 19)  = 9.0_R8;  cont(10, 19)  = 1.0_R8
    call fill_from_nearest_box(buf, cont, n_pre, n_post)
    call check('fill: contagem de caixas vazias', n_pre == NX * NY - 3 .and. n_post == 0)
    call check('fill: empate através da costura dá a média', same(buf(1, 19), 3.0_R8))
    call check('fill: sequência vazia, cada lado com o seu vizinho', &
               same(buf(5, 19), 5.0_R8) .and. same(buf(7, 19), 9.0_R8))
    call check('fill: no meio da sequência, a média', same(buf(6, 19), 7.0_R8))
    call check('fill: caixa com célula não muda', same(buf(2, 19), 5.0_R8) .and. same(cont(2, 19), 2.0_R8))
    call check('fill: caixa preenchida com contagem 0,5', same(cont(1, 19), 0.5_R8))
  end subroutine test_fill_simple

  !> Compara com a busca direta, numa grade de 72 x 36.
  subroutine test_fill_against_search(empty_fraction, name)
    real(R8),         intent(in) :: empty_fraction
    character(len=*), intent(in) :: name
    integer, parameter :: NX = 72, NY = 36
    real(R8) :: buf(NX, NY), cont(NX, NY), expected(NX, NY), x
    integer :: i, j, n_pre, n_post

    do j = 1, NY
      do i = 1, NX
        x = modulo(0.618033988749895_R8 * (i + NX * (j - 1)), 1.0_R8)
        cont(i, j) = merge(0.0_R8, 1.0_R8, x < empty_fraction .or. j == 20 .or. j == NY)
        buf(i, j)  = cont(i, j) * (i + 100.0_R8 * j)
      end do
    end do
    do j = 1, NY
      do i = 1, NX
        expected(i, j) = search(buf, cont > 0.5_R8, i, j)
      end do
    end do
    call fill_from_nearest_box(buf, cont, n_pre, n_post)
    call check('fill: busca direta, '//name, maxval(abs(buf - expected)) < 1.0e-9_R8 .and. n_pre > 0)
  end subroutine test_fill_against_search

  !> Média das caixas com célula à menor distância de (i, j), por busca em
  !! toda a grade.
  function search(buf, has_cell, i, j) result(mean)
    real(R8), intent(in) :: buf(:,:)
    logical,  intent(in) :: has_cell(:,:)
    integer,  intent(in) :: i, j
    real(R8) :: dist(size(buf, 1), size(buf, 2)), mean
    logical  :: tied(size(buf, 1), size(buf, 2))
    integer :: i2, j2

    do j2 = 1, size(buf, 2)
      do i2 = 1, size(buf, 1)
        dist(i2, j2) = norm2(position(i2, j2, shape(buf)) - position(i, j, shape(buf)))
      end do
    end do
    tied = has_cell .and. dist <= minval(dist, has_cell) + 1.0e-9_R8
    mean = sum(buf, tied) / count(tied)
  end function search

  !> Centro da caixa (i, j) na esfera unitária.
  pure function position(i, j, n) result(p)
    integer, intent(in) :: i, j, n(2)
    real(R8) :: p(3), lon, lat

    lon = (i - 0.5_R8) * 2.0_R8 * PI / n(1)
    lat = (j - 0.5_R8) * PI / n(2) - PI / 2.0_R8
    p = [cos(lat) * cos(lon), cos(lat) * sin(lon), sin(lat)]
  end function position

  !> Igualdade a menos de arredondamento.
  pure logical function same(a, b)
    real(R8), intent(in) :: a, b
    same = abs(a - b) <= 1.0e-12_R8 * max(abs(b), 1.0_R8)
  end function same

  !> Imprime PASSOU ou FALHOU e conta a falha.
  subroutine check(name, ok)
    character(len=*), intent(in) :: name
    logical,          intent(in) :: ok

    write(*, '(3A)') merge('PASSOU  ', 'FALHOU  ', ok), name
    if (.not. ok) nfailures = nfailures + 1
  end subroutine check

end program test_exchange_grid
