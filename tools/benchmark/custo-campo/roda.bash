#!/usr/bin/env bash
# =============================================================================
# roda.bash: mede o custo de um campo no cap da atmosfera, na Jaci.
# INPE / CGCT / DIMNT, GT para Acoplamento de Modelos
#
# Compila mede_campo (no nó de login) e submete um job curto que o executa em
# várias combinações de grade de troca, número de PETs e PETs por nó. Não
# roda o MONAN-A nem o oceano, e não usa nem altera o esmApp.
#
# Uso (com o ambiente de run/setenv-gnu.bash carregado):
#   roda.bash [-q FILA] [-w TEMPO] [-n] DIRETORIO
#     -q FILA    fila do PBS (padrão: pesqextra)
#     -w TEMPO   tempo máximo (padrão: 00:20:00)
#     -n         só compila e gera o job, sem submeter
#     DIRETORIO  criado por este script; não pode existir
#
# Resultado: DIRETORIO/custo_campo.txt; tabela com resume_custo_campo.py.
# =============================================================================
set -euo pipefail
AQUI=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
RAIZ=$(cd "${AQUI}/../../.." && pwd)
fila=pesqextra tempo=00:20:00 submete=1
while getopts ":q:w:nh" opt; do
  case "${opt}" in
    q) fila=${OPTARG} ;;
    w) tempo=${OPTARG} ;;
    n) submete=0 ;;
    h) sed -n '2,18p' "$0"; exit 0 ;;
    *) echo "ERRO: opção inválida" >&2; exit 2 ;;
  esac
done
shift $((OPTIND - 1))
[[ $# -eq 1 ]] || { sed -n '2,18p' "$0"; exit 2; }
[[ ! -e "$1" ]] || { echo "ERRO: $1 já existe" >&2; exit 2; }
mkdir -p "$1"
dest=$(cd "$1" && pwd)
bash "${AQUI}/compila.bash" "${dest}/obj"

# Rodadas: PETs, PETs por nó e grade de troca [grau]. As de 64 PETs por nó
# mostram o efeito da memória dividida entre os PETs do nó.
for res in 1.0 0.5; do
  mkdir -p "${dest}/grade-${res}"
  printf '&nuopc_atm\n  exchange_res_deg = %s\n/\n' "${res}" > "${dest}/grade-${res}/nuopc.input"
done
cat > "${dest}/custo_campo.pbs" << FIM
#!/bin/bash
#PBS -N CUSTO-CAMPO
#PBS -q ${fila}
#PBS -l select=8:ncpus=128:mpiprocs=128
#PBS -l place=scatter:excl
#PBS -l walltime=${tempo}
#PBS -j oe
#PBS -o ${dest}/custo_campo.log
# Módulos de run/run_esmApp.jaci (modo PBS)
module purge
module load PrgEnv-gnu craype-x86-turin cray-hdf5-parallel/1.14.3.3
module load cray-netcdf-hdf5parallel/4.9.0.15 cray-parallel-netcdf/1.12.3.15
module load xpmem/0.2.119-1.3_gef379be13330 cray-pals METIS/5.1.0
export SETENV_NO_MODULES=1
source ${RAIZ}/run/setenv-gnu.bash
export OMP_NUM_THREADS=1 ESMF_RUNTIME_COMPLIANCECHECK=OFF
# O mpiexec do PBS não serve ao cray-mpich: usar o do PALS
MPIEXEC=\$(which -a mpiexec | grep -m1 /pals/)
falhas=0
for res in 1.0 0.5; do
  cd ${dest}/grade-\${res} || exit 1
  for caso in "128 128" "256 128" "512 128" "512 64" "1024 128"; do
    read -r pets ppn <<< "\${caso}"
    unset FI_CXI_RX_MATCH_MODE
    # acima de 552 PETs, como em run_esmApp.jaci
    [[ \${pets} -gt 552 ]] && export FI_CXI_RX_MATCH_MODE=hybrid
    echo "RODADA;\${pets};\${ppn};\${res}"
    "\${MPIEXEC}" -n \${pets} --ppn \${ppn} ${dest}/obj/mede_campo \\
      || { echo "FALHOU;\${pets};\${ppn};\${res}"; falhas=\$((falhas + 1)); }
  done
done > ${dest}/custo_campo.txt 2>&1
echo "FIM;falhas;\${falhas}" >> ${dest}/custo_campo.txt
FIM
if [[ ${submete} -eq 1 ]]; then
  echo "Job submetido: $(qsub "${dest}/custo_campo.pbs")"
else
  echo "Job gerado: ${dest}/custo_campo.pbs"
fi
