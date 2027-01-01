#!/usr/bin/env bash
# =============================================================================
# confere-veg.bash: vegetação sintética (&nuopc_veg) de ponta a ponta.
# INPE / CGCT / DIMNT, GT para Acoplamento de Modelos
#
# Compila a árvore de trabalho e liga o programa real (src/main/esmApp.F90),
# com o driver, o mediador, o cap da atmosfera e o componente sintético do
# acoplador. Só os modelos são simulados: a atmosfera
# (tests/veg/simulated_atmosphere.F90, no lugar de mpas_atm_model) e os caps
# do oceano e do gelo (tests/veg/simulated_ocean_ice.F90). A atmosfera
# simulada depende do que recebe do acoplador, de modo que um valor da
# vegetação que chegasse ao contorno mudaria os arquivos dos passos
# seguintes.
#
# Casos (12 passos de 7200 s, concorrente e split em NP processos, salvo
# indicação):
#   desligada   sem &nuopc_veg: a referência
#   zero        6 campos em cada sentido, sem carga
#   ida1, max   1 campo; 20 de ida e 20 de volta
#   desigual    3 de ida e 7 de volta, com carga
#   passo4h     dt_veg = 14400: metade das trocas
#   junto       shared e sequencial, comparado a junto0 (sem &nuopc_veg)
#   meio        grade de troca de 0,5 grau, comparado a meio0 (sem &nuopc_veg),
#               que tem de gravar mom6_import com 720 x 360 pontos
# Em cada um:
#   - os arquivos de diagnóstico (monan_export, monan2_import, mom6_import)
#     têm de ser idênticos, em bytes, aos da rodada sem vegetação;
#   - o relatório do mapa dá 0 diferenças e os dois conectores novos com o
#     número de campos pedido;
#   - o valor que volta à atmosfera é o que ela mandou (faixa, em debug,
#     dentro da faixa enviada e não nula) e o número de trocas é o esperado;
#   - o perfil do ESMF traz as regiões ATM:veg_import, ATM:veg_export e
#     VEG:load, usadas por tools/benchmark/custo-base.
# Uma configuração inválida (21 campos) tem de parar a rodada na leitura.
#
# O teste não mede tempo dos modelos nem usa o MONAN-A, o MOM6 e o SIS2: a
# igualdade bit a bit da rodada completa é conferida no supercomputador
# (tools/dev/valida_rodada.bash).
#
# Uso (na raiz do repositório):
#   ESMFMKFILE=/caminho/esmf.mk tests/veg/confere-veg.bash [SAIDA]
#     SAIDA   diretório de trabalho (padrão: build-local/veg)
#
# Variáveis: MPIRUN (padrão: mpiexec), NP (padrão: 4; mínimo 3),
# FC (padrão: mpif90).
# Código de saída: 0 se tudo dá o esperado; 1 caso contrário; 2 erro de preparo.
# =============================================================================
set -uo pipefail

RAIZ=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
SAIDA=$(mkdir -p "${1:-${RAIZ}/build-local/veg}" && cd "${1:-${RAIZ}/build-local/veg}" && pwd)
MPIRUN=${MPIRUN:-mpiexec}
NP=${NP:-4}
FC=${FC:-mpif90}
DT=7200       # dt_coupling [s]
N_PASSOS=12
[[ -n "${ESMFMKFILE:-}" && -f "${ESMFMKFILE}" ]] || { echo "ERRO: defina ESMFMKFILE" >&2; exit 2; }
[[ ${NP} -ge 3 ]] || { echo "ERRO: o layout split pede NP >= 3" >&2; exit 2; }

mk() { grep "^$1=" "${ESMFMKFILE}" | cut -d= -f2-; }
EINC=$(mk ESMF_F90COMPILEPATHS)
ELIB="$(mk ESMF_F90LINKPATHS) $(mk ESMF_F90LINKRPATHS) $(mk ESMF_F90ESMFLINKLIBS)"

echo "--- compilando a árvore de trabalho"
bash "${RAIZ}/tools/dev/compila-local.bash" -o "${SAIDA}/obj" > "${SAIDA}/compila.txt" \
  || { cat "${SAIDA}/compila.txt"; echo "ERRO: compilação" >&2; exit 2; }
# Os módulos simulados vão para um diretório próprio: têm o nome dos reais.
# Os objetos reais que eles substituem saem da lista de ligação.
TROCADOS=' mpas_atm_model.o mpas_atm_setup.o mom_cap_MONAN.o sis_cap_MONAN.o '
objetos=""
for o in $(python3 "${RAIZ}/tools/dev/dependencias.py" objetos -s "${RAIZ}" \
             -i "${RAIZ}/tests/interfaces" "${RAIZ}/src/main/esmApp.F90"); do
  [[ "${TROCADOS}" == *" ${o} "* ]] || objetos+=" ${o}"
done
( mkdir -p "${SAIDA}/obj/sim" && cd "${SAIDA}/obj" || exit 2
  FL="${EINC} -Jsim -I. -cpp -ffree-line-length-none -fallow-argument-mismatch -fopenmp"
  FL+=" -O2 -g -ffp-contract=off -fcheck=all"
  for f in tests/veg/simulated_atmosphere tests/veg/simulated_ocean_ice src/main/esmApp; do
    # shellcheck disable=SC2086
    ${FC} ${FL} -c "${RAIZ}/${f}.F90" -o "sim/${f##*/}.o" || exit 1
  done
  # shellcheck disable=SC2086,SC2046
  ${FC} -o esmApp sim/*.o ${objetos} ${ELIB} $(nf-config --flibs) -fopenmp
) > "${SAIDA}/liga.txt" 2>&1 || { cat "${SAIDA}/liga.txt"; echo "ERRO: ligação" >&2; exit 2; }

# Supergrid regular de 144 x 72 (grade T de 72 x 36), sem os polos
python3 - "${SAIDA}/hgrid.cdl" << 'EOF'
import sys
nx, ny = 144, 72
lon = ', '.join('%.6f' % (-300.0 + 360.0*i/nx) for j in range(ny + 1) for i in range(nx + 1))
lat = ', '.join('%.6f' % (-84.0 + 168.0*j/ny) for j in range(ny + 1) for i in range(nx + 1))
with open(sys.argv[1], 'w') as arq:
    arq.write('netcdf hgrid {\ndimensions: nyp = %d ; nxp = %d ; nx = %d ; ny = %d ;\n'
              'variables: double x(nyp, nxp) ; double y(nyp, nxp) ;\n'
              'data:\n x = %s ;\n y = %s ;\n}\n' % (ny + 1, nx + 1, nx, ny, lon, lat))
EOF
ncgen -o "${SAIDA}/ocean_hgrid.nc" "${SAIDA}/hgrid.cdl" || { echo "ERRO: ncgen" >&2; exit 2; }

falhas=0
falha() { echo "FALHOU  $*"; falhas=$((falhas + 1)); }

prepara() {   # prepara CASO split|shared [linhas de &nuopc_veg]
  local dir="${SAIDA}/$1" modo=concurrent layout=split atm=$((NP - 2)) um=1
  [[ $2 == split ]] || { modo=sequential; layout=shared; atm=0; um=0; }
  rm -rf "${dir}" && mkdir -p "${dir}/INPUT"
  cp "${SAIDA}/ocean_hgrid.nc" "${dir}/INPUT/"
  cat > "${dir}/nuopc.input" << EOF
&nuopc_driver
  start_date = '2026-03-29'
  stop_date = '2026-03-30'
  dt_coupling = ${DT}
  log_level = 'debug'
/
&nuopc_petlayout
  coupling_mode = '${modo}'
  pet_layout = '${layout}'
  atm_pet_count = ${atm}
  ocn_pet_count = ${um}
  ice_pet_count = ${um}
/
&nuopc_atm
  exchange_res_deg = ${RES_TROCA:-1.0}
/
&nuopc_netcdf
  write_netcdf = .true.
/
&nuopc_docn
  write_import_diag = .true.
/
EOF
  printf '&mom6_output\n  write_import_diag = .true.\n/\n' > "${dir}/mom6_output.nml"
  [[ $# -lt 3 ]] || printf '&nuopc_veg\n%s\n/\n' "$3" >> "${dir}/nuopc.input"
}

roda() {      # roda CASO
  ( cd "${SAIDA}/$1" && ESMF_RUNTIME_PROFILE=ON ESMF_RUNTIME_PROFILE_OUTPUT='TEXT SUMMARY' \
      OMP_NUM_THREADS=1 timeout 120 ${MPIRUN} -np "${NP}" "${SAIDA}/obj/esmApp" ) \
    > "${SAIDA}/$1/execucao.txt" 2>&1
}

referencia() {   # referencia CASO split|shared
  echo "--- caso $1 (sem vegetação)"
  prepara "$1" "$2"
  roda "$1" || { tail -20 "${SAIDA}/$1/execucao.txt"; echo "ERRO: a rodada $1 falhou" >&2; exit 2; }
  if grep -hq 'vegetacao\|VEG' "${SAIDA}/$1"/logs/PET*; then falha "$1: a vegetação aparece no log"; fi
  local n
  n=$(find "${SAIDA}/$1" -name '*_*.nc' -not -path '*/INPUT/*' | wc -l)
  if [[ ${n} -ge $((3*N_PASSOS)) ]]; then
    echo "PASSOU  $1: ${n} arquivos de diagnóstico"
  else
    falha "$1: só ${n} arquivos de diagnóstico"
  fi
}

compara_arquivos() {   # compara_arquivos CASO REFERENCIA
  local a="${SAIDA}/$2" b="${SAIDA}/$1" f lista_a lista_b n=0
  lista_a=$(cd "${a}" && find . -name '*.nc' | sort)
  lista_b=$(cd "${b}" && find . -name '*.nc' | sort)
  [[ "${lista_a}" == "${lista_b}" ]] || falha "$1: lista de arquivos diferente de $2"
  for f in ${lista_a}; do
    if cmp -s "${a}/${f}" "${b}/${f}"; then n=$((n + 1)); else falha "$1: ${f} difere"; fi
  done
  echo "        $1: ${n} arquivos idênticos aos de $2"
}

caso() {      # caso CASO REFERENCIA split|shared N_IDA N_VOLTA DT_VEG CARGA
  local dir="${SAIDA}/$1" antes=${falhas} trocas esperado n r dt=$6
  [[ ${dt} -gt 0 ]] || dt=${DT}
  echo "--- caso $1: $4 campo(s) de ida, $5 de volta, dt_veg=$6, veg_load=$7, $3"
  prepara "$1" "$3" "  veg_model='synth'
  veg_fields_in=$4
  veg_fields_out=$5
  dt_veg=$6
  veg_load=$7"
  roda "$1" || { tail -20 "${dir}/execucao.txt"; falha "$1: a rodada parou com erro"; return; }
  compara_arquivos "$1" "$2"

  cat "${dir}"/logs/PET* > "${dir}/logs.txt"
  grep -q "conector MPAS -> VEG: $4 campo(s)" "${dir}/logs.txt" || falha "$1: conector MPAS -> VEG"
  grep -q "conector VEG -> MPAS: $5 campo(s)" "${dir}/logs.txt" || falha "$1: conector VEG -> MPAS"
  grep -q 'conferencia do mapa: 0 diferenca(s)' "${dir}/logs.txt" || falha "$1: conferência do mapa"
  if grep -q ' ERROR ' "${dir}/logs.txt"; then falha "$1: há ERROR no log"; fi

  # Uma linha de debug por campo, PET da atmosfera e troca
  trocas=$((N_PASSOS*DT/dt))
  n=$(grep -c 'vegetacao: Sv_v2a_' "${dir}/logs.txt")
  esperado=$((trocas*$5*$( [[ $3 == split ]] && echo $((NP - 2)) || echo "${NP}" )))
  [[ ${n} -eq ${esperado} ]] || falha "$1: ${n} linhas de recepção; esperado ${esperado}"
  # Volta k = cópia da ida mod(k-1, N_IDA)+1, e a ida é t2m, q2m, u10, v10
  # em rodízio: depois da primeira troca (valor inicial 0), t2m tem de estar
  # entre 200 e 310 K, e q2m entre 0 e 0,02 kg/kg
  awk -v ida="$4" '
    /vegetacao: Sv_v2a_/ && match($0, /Sv_v2a_[0-9][0-9]/) {
      k = substr($0, RSTART + 7, 2) + 0; pet = $4; vez[pet, k]++
      m = ((k - 1) % ida) % 4; lo = $(NF - 1); hi = $NF
      if (vez[pet, k] <= 1) next
      total++
      if (m == 0 && (lo < 200 || hi > 310)) ruim++
      if (m == 1 && (lo <= 0 || hi > 0.02)) ruim++
      if (m == 2 && (lo < -9 || hi > 9 || lo == hi)) ruim++
      if (m == 3 && (lo < -4 || hi > 4 || lo == hi)) ruim++
    }
    END { exit !(total > 0 && ruim == 0) }' "${dir}/logs.txt" \
    || falha "$1: o valor que volta não é o que foi mandado"

  for r in ATM:veg_import ATM:veg_export VEG:load VEG:copy_fields; do
    grep -q "${r}" "${dir}/ESMF_Profile.summary" || falha "$1: região ${r} fora do perfil"
  done
  [[ ${falhas} -ne ${antes} ]] || echo "PASSOU  $1"
}

referencia desligada split
caso zero     desligada split  6  6    0   0
caso ida1     desligada split  1  1    0   0
caso max      desligada split 20 20    0   0
caso desigual desligada split  3  7    0 200
caso passo4h  desligada split  6  6 14400   0
referencia junto0 shared
caso junto    junto0    shared 6  6    0   0
RES_TROCA=0.5
referencia meio0 split
for f in "${SAIDA}"/meio0/diag_import/mom6_import_*.nc; do
  ncdump -h "${f}" | tr -d '\t ' | grep -cE '^(lon=720|lat=360);' | grep -qx 2 \
    || falha "meio0: ${f##*/} sem 720 x 360 pontos"
done
caso meio     meio0     split  6  6    0   0
RES_TROCA=1.0

echo "--- caso invalido: 21 campos"
prepara invalido split "  veg_model='synth'
  veg_fields_in=21"
if roda invalido; then
  falha "invalido: a rodada devia parar na leitura"
elif grep -q 'veg_fields_in e veg_fields_out devem estar entre 1 e 20' "${SAIDA}/invalido/execucao.txt"; then
  echo "PASSOU  invalido: recusado na leitura"
else
  falha "invalido: sem a mensagem da validação"
fi

if [[ ${falhas} -eq 0 ]]; then
  echo "RESULTADO: vegetação sintética como esperado"
  exit 0
fi
echo "RESULTADO: ${falhas} falha(s); rodadas em ${SAIDA}"
exit 1
