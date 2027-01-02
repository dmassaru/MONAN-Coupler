!> @file mpas_nearest_fill.F90
!! @brief Preenchimento das caixas sem célula pela caixa com célula mais próxima.
!!
!! Numa grade de troca mais fina que 1 grau, boa parte das caixas não contém
!! o centro de nenhuma célula do MONAN-A: em 0,5 grau são 259200 caixas para
!! 163842 células (malha de 60 km). O preenchimento por passadas
!! (fill_empty_bins, em mpas_cell_binning) usa como vizinha a caixa que
!! acabou de preencher e, com muitas caixas vazias seguidas, arrasta valores
!! na direção dos laços (para leste e para o norte). Aqui, cada caixa vazia
!! recebe o valor da caixa com célula mais próxima na esfera, e uma caixa
!! preenchida nunca serve de origem: o resultado não depende da ordem.
!!
!! A caixa de origem depende só da posição das células, que não muda durante
!! a rodada. Por isso a busca (nearest_map) é feita uma vez, e cada troca só
!! aplica o resultado (fill_from_map).
!!
!! Cálculo puro, sem ESMF_State e sem MPI, testado com valor esperado
!! (tests/unit/test_exchange_grid.F90).
!!
!! INPE / CGCT / DIMNT, GT Acoplamento de Modelos.

module mpas_nearest_fill_mod

  use ESMF,                  only : ESMF_KIND_R8
  use coupler_constants_mod, only : DEG2RAD
  use cpl_grids_mod,         only : center_lat_west180

  implicit none
  private

  public :: nearest_map_t, nearest_map, fill_from_map

  integer, parameter :: R8 = ESMF_KIND_R8

  !> Caixas de origem de cada caixa vazia. Caixas por posição na grade,
  !! column-major. As origens de hole(k) são source(first(k):first(k+1)-1).
  type :: nearest_map_t
    integer, allocatable :: hole(:)     !< caixas vazias
    integer, allocatable :: first(:)    !< início das origens de cada uma
    integer, allocatable :: source(:)   !< caixas com célula, na ordem da busca
  end type nearest_map_t

  !> Geometria da grade regular, para a distância entre centros de caixas.
  !! O quadrado da metade da corda entre (i, j) e (i+di, j2) é
  !! sin2_dlat(|j2-j|) + cos_lat(j)*cos_lat(j2)*sin2_dlon(di).
  type :: box_geometry_t
    real(R8), allocatable :: cos_lat(:)     !< cosseno da latitude do centro
    real(R8), allocatable :: sin2_dlat(:)   !< sin²(dlat/2), de 0 a ny-1 linhas
    real(R8), allocatable :: sin2_dlon(:)   !< sin²(dlon/2), de 0 a nx/2 colunas
  end type box_geometry_t

  !> Caixas com célula à menor distância encontrada numa busca.
  type :: nearest_t
    real(R8) :: dist = huge(1.0_R8) / 2.0_R8   !< quadrado da metade da corda
    integer, allocatable :: boxes(:)           !< caixas a essa distância
  end type nearest_t

  !> Diferença relativa até a qual duas distâncias são a mesma: cobre o
  !! arredondamento, para que caixas simétricas empatem.
  real(R8), parameter :: TIE_TOL = 1.0e-9_R8

contains

  !> @brief Procura, para cada caixa vazia, a caixa com célula mais próxima na
  !! esfera, ou todas as que estão à mesma menor distância.
  !!
  !! Numa grade sem nenhuma célula não há origem: o mapa fica sem caixas.
  !!
  !! @param[in] has_cell  caixas com célula (nx, ny), nx par
  pure function nearest_map(has_cell) result(map)
    logical, intent(in) :: has_cell(:,:)
    type(nearest_map_t) :: map

    type(box_geometry_t) :: geometry
    type(nearest_t) :: best
    integer, allocatable :: larger(:)
    integer :: i, j, n_holes, n_sources

    n_holes = merge(count(.not. has_cell), 0, any(has_cell))
    allocate(map%hole(n_holes), map%first(n_holes + 1), map%source(2 * n_holes))
    map%first(1) = 1
    if (n_holes == 0) return

    geometry  = box_geometry(size(has_cell, 1), size(has_cell, 2))
    n_holes   = 0
    n_sources = 0
    do j = 1, size(has_cell, 2)
      do i = 1, size(has_cell, 1)
        if (has_cell(i, j)) cycle
        best = nearest_boxes(i, j, has_cell, geometry)
        if (n_sources + size(best%boxes) > size(map%source)) then
          allocate(larger(2 * size(map%source) + size(best%boxes)))
          larger(1:n_sources) = map%source(1:n_sources)
          call move_alloc(larger, map%source)
        end if
        map%source(n_sources+1:n_sources+size(best%boxes)) = best%boxes
        n_sources = n_sources + size(best%boxes)
        n_holes   = n_holes + 1
        map%hole(n_holes)      = (j - 1) * size(has_cell, 1) + i
        map%first(n_holes + 1) = n_sources + 1
      end do
    end do
    map%source = map%source(1:n_sources)
  end function nearest_map

  !> @brief Dá a cada caixa vazia a média das suas caixas de origem. Uma caixa
  !! preenchida nunca é origem de outra.
  !!
  !! A soma segue a ordem da busca: outra ordem mudaria o último bit.
  !!
  !! @param[in]    map     resultado de nearest_map
  !! @param[inout] values  valores por campo e caixa (campo, caixa)
  pure subroutine fill_from_map(map, values)
    type(nearest_map_t), intent(in)    :: map
    real(R8),            intent(inout) :: values(:,:)
    real(R8) :: total(size(values, 1))
    integer  :: h, k

    do h = 1, size(map%hole)
      total = 0.0_R8
      do k = map%first(h), map%first(h+1) - 1
        total = total + values(:, map%source(k))
      end do
      values(:, map%hole(h)) = total / real(map%first(h+1) - map%first(h), R8)
    end do
  end subroutine fill_from_map

  !> @brief Tabelas de seno e cosseno da grade regular nx x ny.
  !!
  !! @param[in] nx, ny  pontos em longitude e em latitude
  pure function box_geometry(nx, ny) result(geometry)
    integer, intent(in) :: nx, ny
    type(box_geometry_t) :: geometry
    integer :: k

    allocate(geometry%cos_lat(ny), geometry%sin2_dlat(0:ny-1), geometry%sin2_dlon(0:nx/2))
    geometry%cos_lat   = [(cos(center_lat_west180(k, ny) * DEG2RAD), k = 1, ny)]
    geometry%sin2_dlat = [(sin(0.5_R8 * k * (180.0_R8/ny) * DEG2RAD)**2, k = 0, ny - 1)]
    geometry%sin2_dlon = [(sin(0.5_R8 * k * (360.0_R8/nx) * DEG2RAD)**2, k = 0, nx/2)]
  end function box_geometry

  !> @brief Caixas com célula à menor distância de (i, j).
  !!
  !! Procura linha a linha, afastando-se de j, e em cada linha para leste e
  !! para oeste ao mesmo tempo. A distância cresce com o afastamento em
  !! latitude e em longitude, e por isso a busca para assim que passa da
  !! menor distância encontrada.
  !!
  !! @param[in] i, j      caixa vazia
  !! @param[in] has_cell  caixas com célula (ao menos uma)
  !! @param[in] geometry  tabelas da grade (box_geometry)
  pure function nearest_boxes(i, j, has_cell, geometry) result(best)
    integer,              intent(in) :: i, j
    logical,              intent(in) :: has_cell(:,:)
    type(box_geometry_t), intent(in) :: geometry
    type(nearest_t) :: best

    real(R8) :: dist, weight
    integer  :: di, j2, k, nx, side

    nx = size(has_cell, 1)
    allocate(best%boxes(0))
    do k = 0, size(has_cell, 2) - 1
      if (geometry%sin2_dlat(k) > best%dist * (1.0_R8 + TIE_TOL)) exit
      do side = -1, merge(-1, 1, k == 0), 2
        j2 = j + side * k
        if (j2 < 1 .or. j2 > size(has_cell, 2)) cycle
        weight = geometry%cos_lat(j) * geometry%cos_lat(j2)
        do di = 0, nx / 2
          dist = geometry%sin2_dlat(k) + weight * geometry%sin2_dlon(di)
          if (dist > best%dist * (1.0_R8 + TIE_TOL)) exit
          call consider(best, modulo(i - 1 + di, nx) + 1, j2, dist, has_cell)
          if (di > 0 .and. 2 * di < nx) &
            call consider(best, modulo(i - 1 - di, nx) + 1, j2, dist, has_cell)
        end do
      end do
    end do
  end function nearest_boxes

  !> @brief Leva a caixa (i2, j2) em conta na busca, se ela tem célula: recomeça a
  !! lista se está mais perto que as anteriores, e entra nela se empata.
  !!
  !! @param[inout] best      caixas mais próximas até agora
  !! @param[in]    i2, j2    caixa visitada
  !! @param[in]    dist      distância dela (quadrado da metade da corda)
  !! @param[in]    has_cell  caixas com célula
  pure subroutine consider(best, i2, j2, dist, has_cell)
    type(nearest_t), intent(inout) :: best
    integer,         intent(in)    :: i2, j2
    real(R8),        intent(in)    :: dist
    logical,         intent(in)    :: has_cell(:,:)

    integer :: box

    if (.not. has_cell(i2, j2)) return
    box = (j2 - 1) * size(has_cell, 1) + i2
    if (dist < best%dist * (1.0_R8 - TIE_TOL)) then
      best%dist  = dist
      best%boxes = [box]
    else
      best%boxes = [best%boxes, box]
    end if
  end subroutine consider

end module mpas_nearest_fill_mod
