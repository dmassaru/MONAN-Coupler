#!/usr/bin/env bash
#=============================================================================
# roda-c0-mpas.sh: experimento C0 do benchmark do custo base.
#
# Roda o MONAN-A (atmosphere_model autônomo) uma vez, sem acoplador, e grava
# o tempo de execução do mpiexec. O tempo por fase vem da tabela de timers do
# MPAS no fim de log.atmosphere.0000.out (lida por extrai_custo_base.py).
#
# Uso (no diretório C0 criado por prepara-experimentos.sh, nó de login):
#   bash roda-c0-mpas.sh [--npes 128] [--exe atmosphere_model]
#                        [--ppn 128] [--queue pesqextra] [--walltime 01:00:00]
#
# Topologia: nós exclusivos (place=scatter:excl), até PPN ranks por
# nó, um por core físico. Com NPES = 128, é 1 nó, como o bloco da atmosfera no
# C1 (run_esmApp.jaci alinha cada bloco a fronteiras de nó). SUPOSIÇÃO S2: com isso a atmosfera de C0 e a de C1
# disputam os mesmos recursos de nó; conferir no banner TOPO de C1.
# Mais de um nó: teste de escalabilidade (../escala-mpas).
#
# INPE / CGCT / DIMNT, GT Acoplamento de Modelos
#=============================================================================
set -euo pipefail

NPES="${NPES:-128}"
PPN="${PPN:-128}"
QUEUE="${QUEUE:-pesqextra}"
WALLTIME="${WALLTIME:-01:00:00}"
POLL="${POLL:-30}"
EXE=""
MPIEXEC="${MPIEXEC:-}"

morre() { printf '\nERRO: %s\n' "$*" >&2; exit 1; }
ok()    { printf '   OK      %s\n' "$*"; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --npes)     NPES="$2";     shift 2 ;;
    --ppn)      PPN="$2";      shift 2 ;;
    --exe)      EXE="$2";      shift 2 ;;
    --queue)    QUEUE="$2";    shift 2 ;;
    --walltime) WALLTIME="$2"; shift 2 ;;
    -h|--help)  sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) morre "opção desconhecida: $1" ;;
  esac
done

[[ "${NPES}" =~ ^[1-9][0-9]*$ && "${PPN}" =~ ^[1-9][0-9]*$ ]] || morre "--npes e --ppn: inteiros positivos"
(( NPES <= PPN || NPES % PPN == 0 )) || morre "--npes ${NPES} não é múltiplo de --ppn ${PPN}"
NOS=$(( (NPES + PPN - 1) / PPN ))
POR_NO=$(( NPES / NOS ))

D="$(pwd)"
EXE="${EXE:-${D}/atmosphere_model}"
[[ -x "${EXE}" ]] || morre "atmosphere_model não encontrado (use --exe)"
grep -aq 'gfortran-coupler-xd2000' "${EXE}" 2>/dev/null \
  && morre "${EXE} é o binário do acoplador; C0 precisa do alvo autônomo"
compgen -G "${D}/x1.*.graph.info.part.${NPES}" > /dev/null \
  || morre "partição x1.*.graph.info.part.${NPES} ausente"
[[ -e "${D}/log.atmosphere.0000.out" ]] \
  && morre "log.atmosphere.0000.out já existe: C0 já rodou neste diretório"

# mpiexec do PALS (mesma regra do run_esmApp.jaci); resolvido dentro do job.
mkdir -p "${D}/logs"
cat > "${D}/c0-mpas.pbs" << PBSEOF
#!/bin/bash
#PBS -N bench-C0
#PBS -q ${QUEUE}
#PBS -l select=${NOS}:ncpus=${POR_NO}:mpiprocs=${POR_NO}
#PBS -l place=scatter:excl
#PBS -l walltime=${WALLTIME}
#PBS -j oe
#PBS -o ${D}/logs/c0_run.log

cd ${D} || exit 1
module purge
module load PrgEnv-gnu craype-x86-turin cray-hdf5-parallel/1.14.3.3 \\
            cray-netcdf-hdf5parallel/4.9.0.15 cray-parallel-netcdf/1.12.3.15 \\
            xpmem/0.2.119-1.3_gef379be13330 cray-pals METIS/5.1.0
export GFORTRAN_CONVERT_UNIT=big_endian:101
export OMP_NUM_THREADS=1
export LD_LIBRARY_PATH="${ESMF_LIBDIR:-}\${LD_LIBRARY_PATH:+:\${LD_LIBRARY_PATH}}"

MPIEXEC="${MPIEXEC}"
if [[ -z "\${MPIEXEC}" ]]; then
  for _c in \$(which -a mpiexec 2>/dev/null); do
    case "\${_c}" in */pals/*) MPIEXEC="\${_c}"; break ;; esac
  done
fi
[[ -n "\${MPIEXEC}" ]] || { echo "ERRO: mpiexec do PALS não encontrado"; exit 127; }

echo "BENCH C0  nós=\$(sort -u \${PBS_NODEFILE} | tr '\n' ' ')  NPES=${NPES}"
echo "BENCH C0  executavel=${EXE}"
t0=\$(date +%s.%N)
"\${MPIEXEC}" -n ${NPES} ${EXE}
rc=\$?
t1=\$(date +%s.%N)
echo "BENCH C0  rc=\${rc}  parede_mpiexec_s=\$(awk -v a="\${t0}" -v b="\${t1}" 'BEGIN{printf "%.3f", b-a}')"
exit \${rc}
PBSEOF
ok "PBS gerado: ${D}/c0-mpas.pbs"

jid="$(qsub "${D}/c0-mpas.pbs")" || morre "qsub falhou"
echo "   job ${jid}; acompanhar com: tail -f ${D}/logs/c0_run.log"
while true; do
  st="$(qstat -x -f "${jid}" 2>/dev/null | awk -F'= ' '/job_state/{gsub(/ /,"",$2); print $2}' || true)"
  [[ -z "${st}" || "${st}" == "F" ]] && break
  sleep "${POLL}"
done

grep -q 'rc=0' "${D}/logs/c0_run.log" 2>/dev/null \
  || morre "C0 não terminou com rc=0; ver ${D}/logs/c0_run.log e log.atmosphere.0000.err"
grep -qi 'total time' "${D}/log.atmosphere.0000.out" \
  || morre "tabela de timers ausente em log.atmosphere.0000.out"
ok "C0 concluído: $(grep -o 'parede_mpiexec_s=[0-9.]*' "${D}/logs/c0_run.log")"
