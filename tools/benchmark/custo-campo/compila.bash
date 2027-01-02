#!/usr/bin/env bash
# =============================================================================
# compila.bash: compila o programa de medição mede_campo.
# INPE / CGCT / DIMNT, GT para Acoplamento de Modelos
#
# Compila os fontes do cap de que o programa precisa, com as opções do
# Makefile, contra as interfaces mínimas de tests/interfaces. Não usa nem
# altera build/, bin/ ou as bibliotecas dos modelos.
#
# Uso:  compila.bash SAIDA      (o executável fica em SAIDA/mede_campo)
# Variáveis: ESMFMKFILE (obrigatória); FC (padrão: o compilador do esmf.mk).
# =============================================================================
set -euo pipefail
[[ $# -eq 1 ]] || { sed -n '2,13p' "$0"; exit 2; }
AQUI=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
RAIZ=$(cd "${AQUI}/../../.." && pwd)
[[ -f "${ESMFMKFILE:-}" ]] || { echo "ERRO: defina ESMFMKFILE" >&2; exit 2; }
command -v nf-config > /dev/null || { echo "ERRO: nf-config não encontrado" >&2; exit 2; }

mk() { sed -n "s/^$1=//p" "${ESMFMKFILE}"; }
deps() { python3 "${RAIZ}/tools/dev/dependencias.py" objetos -s "${RAIZ}" \
           -i "${RAIZ}/tests/interfaces" -i "${AQUI}" "${AQUI}/mede_campo.F90"; }
FC=${FC:-$(mk ESMF_F90COMPILER)}
opcoes="$(mk ESMF_F90COMPILEPATHS) -I$(nf-config --includedir) -I. -J. -cpp -ffree-form"
opcoes+=" -ffree-line-length-none -fopenmp -fallow-argument-mismatch -ffpe-summary=none"
opcoes+=" -O2 -ffp-contract=off -g -fcheck=all -fbacktrace"
bibliotecas="$(mk ESMF_F90LINKPATHS) $(mk ESMF_F90LINKRPATHS) $(mk ESMF_F90ESMFLINKLIBS) $(nf-config --flibs)"

mkdir -p "$1" && cd "$1"
objetos=$(deps)
for o in ${objetos} mede_campo.o; do
  fonte=$(find "${RAIZ}/src" "${RAIZ}/tests/interfaces" "${AQUI}" -name "${o%.o}.F90" | head -1)
  # shellcheck disable=SC2086
  ${FC} ${opcoes} -c "${fonte}" -o "${o}" > "${o%.o}.log" 2>&1 \
    || { tail -20 "${o%.o}.log"; echo "ERRO: ${fonte}" >&2; exit 1; }
done
# shellcheck disable=SC2086
${FC} -o mede_campo mede_campo.o ${objetos} ${bibliotecas} -fopenmp
echo "OK: $(pwd)/mede_campo"
