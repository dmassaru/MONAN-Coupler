#!/usr/bin/env bash
#=============================================================================
# prepara-experimentos.sh: monta os diretórios dos experimentos C0 e C1 do
# benchmark do custo base do acoplamento.
#
#   C0  MONAN-A sozinho: atmosphere_model autônomo (sem acoplador), com o
#       mesmo número de PETs que a atmosfera tem no acoplado (128).
#   C1  sistema acoplado MONAN-A + MOM6 + SIS2, concorrente, split,
#       128 + 20 + 4 = 152 PETs (configuração de produção do nuopc.input).
#
# A diferença C1 - C0, junto com o perfil do ESMF de C1, dá o custo que o
# acoplamento acrescenta à atmosfera: cap, mediador e conectores.
#
# Uso (no nó de login, a partir de qualquer diretório):
#   bash prepara-experimentos.sh --base DIR_EXPERIMENTO --dest DIR_BENCH \
#        [--exe-c0 atmosphere_model] [--npes-c0 128]
#        [--sem-c0] [--veg IDA:VOLTA:CARGA] [--dt-coupling S]
#
#   --base     diretório de um experimento acoplado que já roda (nuopc.input,
#              namelist.atmosphere, streams.atmosphere, x1.*, INPUT/, MOM_*,
#              SIS_*, tabelas). Não é alterado.
#   --dest     onde criar C0/ e C1/ (não pode existir).
#   --exe-c0   atmosphere_model compilado SEM o alvo do acoplador e com
#              PRECISION=double (ver tools/atmos/roda-repro-mpas-standalone.sh).
#   --npes-c0  PETs de C0 (padrão: atm_pet_count do nuopc.input da base).
#   --sem-c0   monta só C1/ (o C0 já foi medido noutro diretório).
#   --veg      experimento C2: o C1/ montado leva a vegetação sintética, com
#              IDA campos da atmosfera para ela, VOLTA de volta e CARGA
#              iterações de cálculo por célula (grupo &nuopc_veg, acrescentado
#              na cópia do nuopc.input). O diretório continua a se chamar C1/,
#              para que roda-c1-perfil.sh e extrai_custo_base.py sirvam sem
#              mudança.
#   --dt-coupling  troca o dt_coupling na cópia do nuopc.input [s].
#
# Regras da cópia (SUPOSIÇÃO S4, conferir na primeira vez):
#   - diretório INPUT/ e entradas grandes só lidas (x1.*, mpas_mesh.nc,
#     OISST*.nc, grid_spec*.nc): link simbólico;
#   - demais diretórios (RESTART/, logs/, diag_*/ ...): criados vazios, para
#     que nenhuma saída caia no diretório da base;
#   - demais arquivos, de qualquer tamanho: cópia. O MOM6 regrava na raiz
#     MOM_IC.nc, tempsalt.nc, ucur.nc e vcur.nc; com link, a rodada
#     escreveria na base (visto no piloto de 24/12/2026, conferência S4).
#
# INPE / CGCT / DIMNT, GT Acoplamento de Modelos
#=============================================================================
set -euo pipefail

BASE=""; DEST=""; EXE_C0=""; NPES_C0=""; SEM_C0=0; VEG=""; DT_NOVO=""
# Entradas da raiz que os modelos só leem: as únicas ligadas por link.
SO_LEITURA=( 'x1.*' 'mpas_mesh.nc' 'OISST*.nc' 'grid_spec*.nc' )
LIMITE_AVISO_MB=50

usage() { sed -n '2,43p' "$0" | sed 's/^# \{0,1\}//'; exit 0; }
morre() { printf '\nERRO: %s\n' "$*" >&2; exit 1; }
ok()    { printf '   OK      %s\n' "$*"; }
info()  { printf '   INFO    %s\n' "$*"; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --base)    BASE="$2";    shift 2 ;;
    --dest)    DEST="$2";    shift 2 ;;
    --exe-c0)  EXE_C0="$2";  shift 2 ;;
    --npes-c0) NPES_C0="$2"; shift 2 ;;
    --sem-c0)  SEM_C0=1;     shift ;;
    --veg)     VEG="$2";     shift 2 ;;
    --dt-coupling) DT_NOVO="$2"; shift 2 ;;
    -h|--help) usage ;;
    *) morre "opção desconhecida: $1 (use --help)" ;;
  esac
done

[[ -n "${BASE}" && -d "${BASE}" ]] || morre "--base DIR é obrigatório e deve existir"
[[ -n "${DEST}" ]] || morre "--dest DIR é obrigatório"
[[ -e "${DEST}" ]] && morre "${DEST} já existe; use outro --dest"
BASE="$(cd "${BASE}" && pwd)"
[[ -f "${BASE}/nuopc.input" ]] || morre "${BASE}/nuopc.input não encontrado"
VEG_IDA=0; VEG_VOLTA=0; VEG_CARGA=0
if [[ -n "${VEG}" ]]; then
  [[ "${VEG}" =~ ^([0-9]+):([0-9]+):([0-9]+)$ ]] || morre "--veg ${VEG}: use IDA:VOLTA:CARGA (ex.: 6:6:0)"
  VEG_IDA=${BASH_REMATCH[1]}; VEG_VOLTA=${BASH_REMATCH[2]}; VEG_CARGA=${BASH_REMATCH[3]}
  (( VEG_IDA >= 1 && VEG_IDA <= 20 && VEG_VOLTA >= 1 && VEG_VOLTA <= 20 )) \
    || morre "--veg ${VEG}: de 1 a 20 campos em cada sentido"
  grep -qi '^[[:space:]]*&nuopc_veg' "${BASE}/nuopc.input" && morre "a base já tem o grupo &nuopc_veg"
fi
[[ -z "${DT_NOVO}" || "${DT_NOVO}" =~ ^[1-9][0-9]*$ ]] || morre "--dt-coupling ${DT_NOVO}: use segundos inteiros"

# Lê uma chave de um grupo do nuopc.input (mesma regra do run_esmApp.jaci).
nuopc_get_in() {
  awk -v grp="$1" -v key="$2" '
    { line = $0; sub(/!.*/, "", line)
      low = tolower(line); gsub(/^[ \t]+|[ \t]+$/, "", low) }
    low ~ ("^&" tolower(grp) "$")              { ingrp = 1; next }
    ingrp && (low == "/" || low == "&end")     { ingrp = 0; next }
    ingrp && low ~ ("^" tolower(key) "[ \t]*=") {
        sub(/^[^=]*=[ \t]*/, "", line); gsub(/[\047\",]/, "", line)
        gsub(/^[ \t]+|[ \t]+$/, "", line); print line; exit }
  ' "$3"
}

NI="${BASE}/nuopc.input"
ATM_N="$(nuopc_get_in nuopc_petlayout atm_pet_count "${NI}")"
OCN_N="$(nuopc_get_in nuopc_petlayout ocn_pet_count "${NI}")"
ICE_N="$(nuopc_get_in nuopc_petlayout ice_pet_count "${NI}")"
MODO="$(nuopc_get_in nuopc_petlayout coupling_mode "${NI}")"
START="$(nuopc_get_in nuopc_driver start_date "${NI}")"
STOP="$(nuopc_get_in nuopc_driver stop_date "${NI}")"
DT_CPL="${DT_NOVO:-$(nuopc_get_in nuopc_driver dt_coupling "${NI}")}"
DT_ATM="$(nuopc_get_in nuopc_driver dt_atm "${NI}")"
LOG_KIND="$(nuopc_get_in nuopc_driver log_kind "${NI}")"
LOG_LEVEL="$(nuopc_get_in nuopc_driver log_level "${NI}")"
NPES_C1=$(( ${ATM_N:-0} + ${OCN_N:-0} + ${ICE_N:-0} ))
NPES_C0="${NPES_C0:-${ATM_N}}"

echo
echo "== Configuração lida de ${NI} =="
info "coupling_mode=${MODO}  atm=${ATM_N} ocn=${OCN_N} ice=${ICE_N}  total C1=${NPES_C1}"
info "período ${START} a ${STOP}, dt_coupling=${DT_CPL} s, dt_atm=${DT_ATM} s"
[[ -z "${VEG}" ]] || info "C2: vegetação sintética, ${VEG_IDA} campo(s) de ida, ${VEG_VOLTA} de volta, carga ${VEG_CARGA}"
[[ "${NPES_C1}" -eq 152 ]] || info "AVISO: total ${NPES_C1}, não 152 (o benchmark segue, mas anote)"
[[ "${MODO,,}" == "concurrent" ]] || info "AVISO: coupling_mode=${MODO}; o plano supõe concurrent"
# O analisa_balanceamento_pets.py e a contagem de campos por conector leem os
# logs por PET e as linhas de nível INFO.
[[ "${LOG_KIND:-multi}" == "multi" ]] || morre "log_kind=${LOG_KIND}: o benchmark exige 'multi'"
[[ "${LOG_LEVEL:-info}" != "warning" ]] || morre "log_level=warning: o benchmark exige 'info'"

# Duração do período em formato MPAS (D_HH:MM:SS), para o C0.
t0=$(date -u -d "${START}" +%s); t1=$(date -u -d "${STOP}" +%s)
(( t1 > t0 )) || morre "stop_date não é posterior a start_date"
dur=$(( t1 - t0 ))
DURACAO_MPAS="$(printf '%d_%02d:%02d:%02d' $(( dur / 86400 )) $(( dur % 86400 / 3600 )) \
                $(( dur % 3600 / 60 )) $(( dur % 60 )))"

#-----------------------------------------------------------------------------
# Cópia de um diretório de experimento, com as regras do cabeçalho.
#-----------------------------------------------------------------------------
so_leitura() {   # $1 = nome; verdadeiro se casa com SO_LEITURA
  local pat
  for pat in "${SO_LEITURA[@]}"; do
    # shellcheck disable=SC2053
    [[ "$1" == ${pat} ]] && return 0
  done
  return 1
}

copia_experimento() {   # $1 = destino
  local d="$1" item nome tam
  mkdir -p "${d}"
  shopt -s nullglob dotglob
  for item in "${BASE}"/*; do
    nome="$(basename "${item}")"
    case "${nome}" in
      PET*.esmApp.log|ESMF_Profile.*|esmApp-integrado.pbs|log.atmosphere.*|.git) continue ;;
    esac
    if [[ -d "${item}" ]]; then
      if [[ "${nome}" == "INPUT" ]]; then ln -s "${item}" "${d}/${nome}"
      else mkdir -p "${d}/${nome}"; fi
    else
      if so_leitura "${nome}"; then
        ln -s "$(readlink -f "${item}")" "${d}/${nome}"
      else
        tam=$(( $(stat -L -c %s "${item}") / 1048576 ))
        (( tam > LIMITE_AVISO_MB )) && \
          printf '  cópia de %s (%d MB): pode ser regravado pela rodada\n' "${nome}" "${tam}"
        cp -pL "${item}" "${d}/${nome}"
      fi
    fi
  done
  shopt -u nullglob dotglob
}

mkdir -p "${DEST}"
DEST="$(cd "${DEST}" && pwd)"

echo
echo "== C1: acoplado, ${NPES_C1} PETs =="
copia_experimento "${DEST}/C1"
if [[ -n "${DT_NOVO}" ]]; then
  sed -i -E "s|^([[:space:]]*dt_coupling[[:space:]]*=[[:space:]]*)[0-9]+|\1${DT_NOVO}|" "${DEST}/C1/nuopc.input"
  [[ "$(nuopc_get_in nuopc_driver dt_coupling "${DEST}/C1/nuopc.input")" == "${DT_NOVO}" ]] \
    || morre "dt_coupling não encontrado no nuopc.input da base"
  ok "dt_coupling = ${DT_NOVO} s"
fi
if [[ -n "${VEG}" ]]; then
  cat >> "${DEST}/C1/nuopc.input" << EOF

&nuopc_veg
  veg_model      = 'synth'
  veg_fields_in  = ${VEG_IDA}
  veg_fields_out = ${VEG_VOLTA}
  dt_veg         = 0
  veg_load       = ${VEG_CARGA}
/
EOF
  ok "&nuopc_veg acrescentado ao nuopc.input"
fi
ok "C1 montado em ${DEST}/C1"

CONFIG_DT="$(sed -n -E "s/^\s*config_dt\s*=\s*([0-9.eEdD+-]+).*/\1/p" "${BASE}/namelist.atmosphere" | head -1)"
if [[ ${SEM_C0} -eq 0 ]]; then
echo
echo "== C0: MONAN-A sozinho, ${NPES_C0} PETs =="
copia_experimento "${DEST}/C0"
C0="${DEST}/C0"
# Arquivos que só o acoplado usa ficam, mas não atrapalham o MPAS autônomo.
[[ -f "${C0}/namelist.atmosphere" ]] || morre "namelist.atmosphere ausente na base"
compgen -G "${C0}/x1.*.graph.info.part.${NPES_C0}" > /dev/null \
  || morre "partição x1.*.graph.info.part.${NPES_C0} ausente (gere com tools/atmos/gen-metis.bash)"

# SUPOSIÇÃO S1: no acoplado a janela vem do nuopc.input; no autônomo vem do
# namelist. Reescrevemos config_start_time e config_run_duration NA CÓPIA,
# para que C0 integre exatamente o mesmo período que C1.
#
# O passo de tempo NÃO é reescrito. No acoplado, o relógio do MPAS avança com
# o config_dt do namelist.atmosphere (mpas_atm_core.F); o dt_atm do
# nuopc.input só é guardado pelo cap (atm_state%dt_seconds) e não muda o
# passo. C0 tem de usar o mesmo config_dt que C1, que é o da base.
[[ -n "${CONFIG_DT}" ]] || morre "config_dt ausente no namelist.atmosphere da base"
if awk -v a="${CONFIG_DT}" -v b="${DT_ATM}" 'BEGIN { exit !(a + 0 != b + 0) }'; then
  info "AVISO: config_dt=${CONFIG_DT} s no namelist.atmosphere, dt_atm=${DT_ATM} s no nuopc.input."
  info "       O acoplado usa o config_dt; C0 fica com ${CONFIG_DT} s, como C1."
fi
sed -i -E \
  -e "s|^(\s*config_start_time\s*=\s*).*|\1'${START}_00:00:00'|" \
  -e "s|^(\s*config_run_duration\s*=\s*).*|\1'${DURACAO_MPAS}'|" \
  "${C0}/namelist.atmosphere"
grep -qE "^\s*config_run_duration" "${C0}/namelist.atmosphere" \
  || morre "config_run_duration ausente no namelist.atmosphere da base; acrescente-o"
ok "namelist de C0: início ${START}_00:00:00, duração ${DURACAO_MPAS}, config_dt ${CONFIG_DT} s (o da base)"

if [[ -n "${EXE_C0}" ]]; then
  [[ -x "${EXE_C0}" ]] || morre "--exe-c0 ${EXE_C0} não é executável"
  if grep -aq 'gfortran-coupler-xd2000' "${EXE_C0}" 2>/dev/null; then
    morre "${EXE_C0} é o binário do acoplador (-DCOUPLER); C0 precisa do alvo autônomo"
  fi
  ln -sf "$(readlink -f "${EXE_C0}")" "${C0}/atmosphere_model"
  ok "executável de C0: ${EXE_C0}"
else
  info "sem --exe-c0: informe-o depois em roda-c0-mpas.sh --exe"
fi
fi   # SEM_C0

cat > "${DEST}/benchmark.info" << EOF
# Gerado por prepara-experimentos.sh em $(date '+%Y-%m-%d %H:%M:%S')
base=${BASE}
revisao=$(git -C "$(dirname "$0")" describe --tags --always --dirty 2>/dev/null || echo '?')
npes_c0=${NPES_C0}
npes_c1=${NPES_C1}
atm_pet_count=${ATM_N}
ocn_pet_count=${OCN_N}
ice_pet_count=${ICE_N}
coupling_mode=${MODO}
start_date=${START}
stop_date=${STOP}
dt_coupling=${DT_CPL}
dt_atm=${DT_ATM}
config_dt=${CONFIG_DT}
passos_acoplamento=$(( dur / DT_CPL ))
veg_fields_in=${VEG_IDA}
veg_fields_out=${VEG_VOLTA}
veg_load=${VEG_CARGA}
EOF

echo
echo "== Próximos passos =="
[[ ${SEM_C0} -eq 1 ]] || echo "   cd ${DEST}/C0 && bash $(cd "$(dirname "$0")" && pwd)/roda-c0-mpas.sh --npes ${NPES_C0}"
echo "   cd ${DEST}/C1 && bash $(cd "$(dirname "$0")" && pwd)/roda-c1-perfil.sh -n ${NPES_C1}"
echo "   python3 $(cd "$(dirname "$0")" && pwd)/extrai_custo_base.py --bench ${DEST}"
