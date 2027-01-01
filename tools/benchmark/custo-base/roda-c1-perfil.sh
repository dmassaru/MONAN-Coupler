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
#                                hybrid ou software. Com 1064 PETs, no modo
#                                padrão, o job abortou às vezes com "LE
#                                resources not recovered during flow control";
#                                a própria mensagem pede hybrid ou software.
#                                O valor é anotado no benchmark.info.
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

case "${FI_CXI_RX_MATCH_MODE:-}" in
  ""|hardware|hybrid|software) ;;
  *) echo "ERRO: FI_CXI_RX_MATCH_MODE=${FI_CXI_RX_MATCH_MODE}: use hardware, hybrid ou software" >&2; exit 1 ;;
esac

export ESMF_RUNTIME_PROFILE=ON
export ESMF_RUNTIME_PROFILE_OUTPUT="${ESMF_RUNTIME_PROFILE_OUTPUT:-TEXT SUMMARY}"
export BENCH_ROTULO=C1
export PATH="${AQUI}/shim:${PATH}"

echo "BENCH C1: ESMF_RUNTIME_PROFILE=ON, saída '${ESMF_RUNTIME_PROFILE_OUTPUT}'"
if [[ -n "${FI_CXI_RX_MATCH_MODE:-}" ]]; then
  export FI_CXI_RX_MATCH_MODE
  echo "BENCH C1: FI_CXI_RX_MATCH_MODE=${FI_CXI_RX_MATCH_MODE}"
  [[ ! -f ../benchmark.info ]] || echo "rede_modo=${FI_CXI_RX_MATCH_MODE}" >> ../benchmark.info
fi
bash "${COUPLER_ROOT}/run/run_esmApp.jaci" "$@"

if [[ -f ESMF_Profile.summary ]]; then
  echo "BENCH C1: ESMF_Profile.summary gerado"
else
  echo "AVISO: ESMF_Profile.summary não encontrado; confira se o .pbs tem o bloco BENCH-PERFIL" >&2
fi
