!> @file mpas_cell_binning.F90
!! @brief Média das células MPAS por caixa da grade regular de troca: cálculo.
!!
!! As etapas de cálculo, sem ESMF_State e sem MPI, da passagem das células à
!! grade (troca 'cap' de ATM@mpas para ATM@atm_cap do mapa de acoplamento).
!! Quem as encadeia, com a comunicação entre PETs, é mpas_grid_exchange.F90.
!! Uma caixa é identificada pela posição na grade, column-major:
!! (jg - 1)*nx + ig. Testes com valor esperado: tests/unit/test_atm_grid.F90.

module mpas_cell_binning_mod

  use ESMF,                  only : ESMF_KIND_R8
  use coupler_constants_mod, only : RAD2DEG
  use cpl_grids_mod,         only : index_trunc, lon_0to360_floor, lon_m180to180_floor
  implicit none
  private

  public :: cell_boxes_east0, cell_boxes_west180
  public :: sum_cells_by_slot, mean_by_box
  public :: fill_empty_bins

  integer, parameter :: R8 = ESMF_KIND_R8

contains

  !> @brief Caixa de cada célula numa grade cuja longitude começa em 0°: a
  !! caixa i cobre [(i-1)*dlon, i*dlon).
  !!
  !! @param[in] lon_rad, lat_rad  centro da célula [rad]
  !! @param[in] nx, ny            tamanho da grade
  elemental integer function cell_boxes_east0(lon_rad, lat_rad, nx, ny) result(box)
    real(R8), intent(in) :: lon_rad, lat_rad
    integer,  intent(in) :: nx, ny
    box = box_at(lon_0to360_floor(lon_rad * RAD2DEG), lat_rad * RAD2DEG, nx, ny)
  end function cell_boxes_east0

  !> @brief Caixa de cada célula numa grade cuja longitude começa em -180°, a
  !! da ESMF_Grid do cap (mpas_create_grid). Contar a partir de 0° deslocaria
  !! os dados em 180°.
  !!
  !! @param[in] lon_rad, lat_rad  centro da célula [rad]
  !! @param[in] nx, ny            tamanho da grade
  elemental integer function cell_boxes_west180(lon_rad, lat_rad, nx, ny) result(box)
    real(R8), intent(in) :: lon_rad, lat_rad
    integer,  intent(in) :: nx, ny
    box = box_at(lon_m180to180_floor(lon_rad * RAD2DEG) + 180.0_R8, lat_rad * RAD2DEG, nx, ny)
  end function cell_boxes_west180

  !> @brief Caixa que contém o ponto a lon graus do início da grade.
  elemental integer function box_at(lon, lat, nx, ny) result(box)
    real(R8), intent(in) :: lon, lat
    integer,  intent(in) :: nx, ny
    box = (index_trunc(lat + 90.0_R8, 180.0_R8 / ny, ny) - 1) * nx &
          + index_trunc(lon, 360.0_R8 / nx, nx)
  end function box_at

  !> @brief Soma das células locais por caixa, para vários campos.
  !!
  !! @param[in]  slot    posição, em sums, da caixa de cada célula
  !! @param[in]  values  valores (célula, campo)
  !! @param[out] sums    somas (campo, posição)
  pure subroutine sum_cells_by_slot(slot, values, sums)
    integer,  intent(in)  :: slot(:)
    real(R8), intent(in)  :: values(:,:)
    real(R8), intent(out) :: sums(:,:)
    integer :: f, k

    sums = 0.0_R8
    do f = 1, size(values, 2)
      do k = 1, size(slot)
        sums(f, slot(k)) = sums(f, slot(k)) + values(k, f)
      end do
    end do
  end subroutine sum_cells_by_slot

  !> @brief Média por caixa, a partir das somas de todos os PETs.
  !!
  !! As somas são feitas na ordem das colunas de sums, a ordem crescente de
  !! PET. Por quê: é comum que células de PETs diferentes caiam na mesma
  !! caixa. Soma de ponto flutuante não é associativa, e o padrão MPI não
  !! exige que a árvore de uma redução (MPI_Reduce) seja idêntica entre
  !! execuções: o último bit poderia variar. Esta ordem é fixa.
  !!
  !! @param[in]  boxes       caixa de cada coluna de sums
  !! @param[in]  sums        somas (campo, coluna)
  !! @param[in]  cell_count  células por caixa, de todos os PETs
  !! @param[out] means       média (campo, caixa); zero na caixa sem célula
  pure subroutine mean_by_box(boxes, sums, cell_count, means)
    integer,  intent(in)  :: boxes(:)
    real(R8), intent(in)  :: sums(:,:)
    integer,  intent(in)  :: cell_count(:)
    real(R8), intent(out) :: means(:,:)
    integer :: k

    means = 0.0_R8
    do k = 1, size(boxes)
      means(:, boxes(k)) = means(:, boxes(k)) + sums(:, k)
    end do
    do k = 1, size(cell_count)
      if (cell_count(k) > 1) means(:, k) = means(:, k) / cell_count(k)
    end do
  end subroutine mean_by_box

  !> @brief Preenche as caixas sem célula Voronoi (count_global < 0,5) com a média
  !! dos vizinhos preenchidos, em n_iter passadas.
  !!
  !! Quando a malha MPAS é mais esparsa que 1°×1°, alguns bins da grade
  !! regular ficam sem nenhum centro Voronoi → count_global=0 → buf=0, com
  !! listras verticais nos campos de fluxo. 12 iterações cobrem lacunas de
  !! até ~12° de largura (a faixa em i_nativo=172..177, no Pacífico, tem ~6°).
  !! A caixa preenchida recebe contagem 0,5 e passa a servir de vizinha na
  !! mesma passada (a ordem dos laços faz parte do resultado). Uma passada que
  !! não preenche nada encerra o laço: as seguintes repetiriam o mesmo estado.
  subroutine fill_empty_bins(n_iter, buf_global, count_global, n_holes_pre, n_holes_post)
    integer, intent(in) :: n_iter
    real(ESMF_KIND_R8), intent(inout) :: buf_global(:,:)
    real(ESMF_KIND_R8), intent(inout) :: count_global(:,:)
    integer, intent(out) :: n_holes_pre
    integer, intent(out) :: n_holes_post
    integer :: di_f
    integer :: dj_f
    integer :: ia_f
    integer :: ii_f
    integer :: ja_f
    integer :: jj_f
    integer :: n_filled
    integer :: n_it
    integer :: n_nbr_f
    integer :: nx
    integer :: ny
    real(ESMF_KIND_R8) :: sum_nbr_f

    nx = size(buf_global, 1)
    ny = size(buf_global, 2)
    n_holes_pre = count(count_global < 0.5_ESMF_KIND_R8)

    do n_it = 1, n_iter
      n_filled = 0
      do jj_f = 1, ny
        do ii_f = 1, nx
          if (count_global(ii_f, jj_f) < 0.5_ESMF_KIND_R8) then
            n_nbr_f   = 0
            sum_nbr_f = 0.0_ESMF_KIND_R8
            do dj_f = -1, 1
              do di_f = -1, 1
                if (di_f == 0 .and. dj_f == 0) cycle
                ia_f = mod(ii_f + di_f - 1 + nx, nx) + 1
                ja_f = max(1, min(jj_f + dj_f, ny))
                if (count_global(ia_f, ja_f) >= 0.5_ESMF_KIND_R8) then
                  sum_nbr_f = sum_nbr_f + buf_global(ia_f, ja_f)
                  n_nbr_f   = n_nbr_f + 1
                end if
              end do
            end do
            if (n_nbr_f > 0) then
              buf_global(ii_f, jj_f)   = sum_nbr_f / real(n_nbr_f, ESMF_KIND_R8)
              count_global(ii_f, jj_f) = 0.5_ESMF_KIND_R8
              n_filled = n_filled + 1
            end if
          end if
        end do
      end do
      if (n_filled == 0) exit
    end do

    n_holes_post = count(count_global < 0.5_ESMF_KIND_R8)
  end subroutine fill_empty_bins

end module mpas_cell_binning_mod
