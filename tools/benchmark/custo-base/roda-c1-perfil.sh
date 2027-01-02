#!/usr/bin/env bash
#=============================================================================
# roda-c1-perfil.sh: experimento C1 do benchmark do custo base.
#
# Roda o sistema acoplado pelo run/run_esmApp.jaci, sem alterá-lo, com o
# perfil de tempo do ESMF ligado (ESMF_RUNTIME_PROFILE=ON). O perfil chega ao
# job pelo intermediário shim/qsub (ver o cabeçalho dele).
#
# Saídas no diretório C1, além das de sempre:
#   ESMF_Profile.summary   tempo por região, resumido sobre todos os PETs
#   logs/PET*.esmApp.log   tabela "Region Timings" de cada PET, no fim do log
#                          (com TEXT; o ESMF 8.9.1 grava a tabela no log do
#                          PET quando log_kind = 'multi', e não em
#                          ESMF_Profile.NNN)
#
# Uso (no diretório C1 criado por prepara-experimentos.sh, nó de login):
#   bash roda-c1-perfil.sh -n 152 [demais opções do run_esmApp.jaci]
#
# Variáveis opcionais:
#   ESMF_RUNTIME_PROFILE_OUTPUT  padrão "TEXT SUMMARY"
#   FI_CXI_RX_MATCH_MODE         modo de recepção da rede Slingshot: hardware,
#                                hybrid ou software. Sem ela, vale a regra do
#                                run_esmApp.jaci (hybrid acima de 552 PETs). O
#                                modo do job é anotado no benchmark.info.
#   ESMF_RUNTIME_PROFILE_PETLIST restringe o TEXT por PET (ex.: "0 127 128 147 148")
#
# Custo do próprio perfil: o ESMF mede só as fases dos componentes e
# conectores, poucas centenas de regiões por passo; o acréscimo esperado é
# pequeno, mas o C1 deve ser comparado também a uma rodada sem perfil
# (a de referência de 24/09/2026, 158 s de job) para confirmar.
#
# INPE / CGCT / DIMNT, GT Acoplamento de Modelos
#=============================================================================
set -euo pipefail

AQUI="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
COUPLER_ROOT="${COUPLER_ROOT:-$(cd "${AQUI}/../../.." && pwd)}"
export COUPLER_ROOT

[[ -f nuopc.input ]] || { echo "ERRO: rode no diretório C1 (nuopc.input ausente)" >&2; exit 1; }
if compgen -G "logs/PET*.esmApp.log" > /dev/null || [[ -e ESMF_Profile.summary ]]; then
  echo "ERRO: C1 já tem logs ou perfil; os logs de PET são cumulativos. Use um diretório novo." >&2
  exit 1
fi

export ESMF_RUNTIME_PROFILE=ON
export ESMF_RUNTIME_PROFILE_OUTPUT="${ESMF_RUNTIME_PROFILE_OUTPUT:-TEXT SUMMARY}"
export BENCH_ROTULO=C1
export PATH="${AQUI}/shim:${PATH}"

echo "BENCH C1: ESMF_RUNTIME_PROFILE=ON, saída '${ESMF_RUNTIME_PROFILE_OUTPUT}'"
[[ -z "${FI_CXI_RX_MATCH_MODE:-}" ]] || export FI_CXI_RX_MATCH_MODE
saida=0
bash "${COUPLER_ROOT}/run/run_esmApp.jaci" "$@" || saida=$?
rede="$(sed -n 's/^export FI_CXI_RX_MATCH_MODE=//p' esmApp-integrado.pbs 2>/dev/null || true)"
if [[ -n "${rede}" && -f ../benchmark.info ]]; then
  echo "rede_modo=${rede}" >> ../benchmark.info
fi
[[ ${saida} -eq 0 ]] || exit "${saida}"

if [[ -f ESMF_Profile.summary ]]; then
  echo "BENCH C1: ESMF_Profile.summary gerado"
else
  echo "AVISO: ESMF_Profile.summary não encontrado; confira se o .pbs tem o bloco BENCH-PERFIL" >&2
fi
