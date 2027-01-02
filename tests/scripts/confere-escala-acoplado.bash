#!/usr/bin/env bash
# =============================================================================
# confere-escala-acoplado.bash: prepara_acoplado.py e extrai_acoplado.py, de
# tools/benchmark/escala-mpas, sem a Jaci.
# INPE / CGCT / DIMNT, GT para Acoplamento de Modelos
#
# A base imita a da Jaci: nomes x1.40962.*, partições e malha da atmosfera
# antiga, streams de pacotes desligados, config_len_disp ausente, saídas com
# x40962L55 no nome, arquivos que o MOM6 regrava e o nuopc.input do
# repositório. Os init.nc têm o número real de células, mas só um campo.
# Confere:
#   1. o preparo: malha, link de nome fixo, PETs, benchmark.info e as recusas;
#   2. regdecomp igual a cpl_regdecomp (cpl_grids.F90), com gfortran;
#   3. o run_esmApp.jaci verdadeiro, com --check: nós e ranks por nó;
#   4. o roda-c1-perfil.sh: FI_CXI_RX_MATCH_MODE chega ao job;
#   5. a extração, com perfis e logs fictícios de tempos conhecidos;
#   6. compara_troca.py e mede_rota_oceano.py, com campos de resposta conhecida.
#
# Precisa de ncgen, ncdump (netcdf-bin) e gpmetis (metis); gfortran para 2.
# Uso (na raiz do repositório): tests/scripts/confere-escala-acoplado.bash
# Código de saída: 0 se tudo confere; 1 se algo falhou; 2 erro de preparo.
# =============================================================================
set -uo pipefail

RAIZ=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
E="${RAIZ}/tools/benchmark/escala-mpas"
for c in ncgen ncdump gpmetis; do
  command -v "$c" > /dev/null || { echo "ERRO: $c não encontrado" >&2; exit 2; }
done
T=$(mktemp -d); trap 'rm -rf "${T}"' EXIT
export PYTHONDONTWRITEBYTECODE=1
nfalhas=0
passa()  { if "${@:2}" > "${T}/saida" 2>&1; then printf '  %-60s OK\n' "$1"
           else printf '  %-60s FALHOU\n' "$1"; sed 's/^/      /' "${T}/saida"; nfalhas=$((nfalhas + 1)); fi; }
recusa() { if "${@:3}" > "${T}/saida" 2>&1; then printf '  %-60s FALHOU (aceitou)\n' "$1"; nfalhas=$((nfalhas + 1))
           elif grep -q -- "$2" "${T}/saida"; then printf '  %-60s OK\n' "$1"
           else printf '  %-60s FALHOU (outra causa)\n' "$1"; sed 's/^/      /' "${T}/saida"; nfalhas=$((nfalhas + 1)); fi; }
tem() { grep -qE -- "$2" "$1" || { echo "ausente em $1: $2"; return 1; }; }

# --- Entradas fictícias ------------------------------------------------------
init_nc() {   # init_nc ARQUIVO CELULAS
  ncgen -o "$1" << CDL
netcdf x {
dimensions: nCells = $2 ; nVertLevels = 55 ; nSoilLevels = 4 ; StrLen = 64 ; Time = UNLIMITED ;
variables: char xtime(Time, StrLen) ; double theta(nCells) ;
data: xtime = "2026-03-29_00:00:00" ;
}
CDL
}
B="${T}/base"; G="${T}/malha"; mkdir -p "${B}/INPUT" "${B}/RESTART" "${B}/logs" "${G}"
init_nc "${G}/x1.40962.init.nc" 40962
init_nc "${G}/x1.163842.init.nc" 163842
awk -v n=163842 'BEGIN { print n, n; for (i = 1; i <= n; i++) print (i > 1 ? i - 1 : n), (i < n ? i + 1 : 1) }' \
  > "${G}/x1.163842.graph.info"
ln -s "${G}/x1.40962.init.nc" "${B}/"
touch "${G}/x1.40962.esmf_mesh.nc"; ln -s "${G}/x1.40962.esmf_mesh.nc" "${B}/mpas_mesh.nc"
echo velha > "${B}/x1.40962.graph.info"
for p in 128 256 512 1024; do echo velha > "${B}/x1.40962.graph.info.part.${p}"; done
echo 'netcdf x { dimensions: nx = 360 ; ny = 310 ; }' | ncgen -o "${B}/INPUT/ocean_hgrid.nc"
echo original > "${B}/MOM_IC.nc"
# Bytes que não são UTF-8 antes do LAYOUT, como nos arquivos da Jaci.
printf '!#precisa trocar por LAYOUT = 0,0 ou divis\343o\nLAYOUT = 0, 0\nIO_LAYOUT = 1, 1\n' > "${B}/MOM_input"; printf '! divis\343o\nLAYOUT = 0, 0\n' > "${B}/SIS_input"; touch "${B}/SIS_override"
echo 'LAYOUT = 2, 2' > "${B}/SIS_layout"
echo 'LAYOUT = 2, 2' > "${B}/MOM_layout"    # sobra, como na Jaci: o input.nml não a cita
echo '!LAYOUT = 3, 3' > "${B}/MOM_override"
cat > "${B}/input.nml" << 'NML'
&MOM_input_nml
    output_directory = './',
    parameter_filename = 'MOM_input',
                         'MOM_override' /   ! MOM_layout não entra
&SIS_input_nml
    parameter_filename = 'SIS_input',
                         'SIS_override' /
NML
touch "${B}/log.atmosphere.0000.d0001.out" "${B}"/stream_list.atmosphere.{output,diagnostics,surface} \
      "${B}"/{RRTMG_SW_DATA,RRTMG_LW_DATA,CAM_ABS_DATA,CAM_AEROPT_DATA}.DBL \
      "${B}"/{LANDUSE,VEGPARM,SOILPARM,GENPARM}.TBL
cp "${RAIZ}/nuopc.input" "${B}/"
cat > "${B}/namelist.atmosphere" << 'NML'
&nhyd_model
    config_dt = 600.0
    config_start_time = '2026-03-29_00:00:00'
    config_run_duration = '2_00:00:00'
/
&restart
    config_do_restart = false
/
&decomposition
    config_block_decomp_file_prefix = 'x1.40962.graph.info.part.'
/
&physics
    config_radtlw_interval = '00:30:00'
/
&IAU
    config_IAU_option = 'off'
/
NML
cat > "${B}/streams.atmosphere" << 'XML'
<streams>
<immutable_stream name="input" type="input" filename_template="x1.40962.init.nc" input_interval="initial_only" />
<stream name="diagnostics" type="output" filename_template="MONAN_DIAG_G_MOD_GFS_2026032900_$Y$M$D$h.x40962L55.nc" output_interval="3:00:00" />
<immutable_stream name="iau" type="input" filename_template="x1.40962.AmB.$Y-$M-$D_$h.$m.$s.nc" input_interval="initial_only" />
<stream name="surface" type="input" filename_template="x1.40962.sfc_update.nc" input_interval="none" />
</streams>
XML

# --- 1. Preparo ---------------------------------------------------------------
echo "prepara_acoplado.py"
prep() { python3 "${E}/prepara_acoplado.py" --base "${BASE:-${B}}" --init "${G}/x1.163842.init.nc" \
         --graph "${G}/x1.163842.graph.info" "$@"; }
find "${B}" -type f -exec sha256sum {} + | sort > "${T}/antes"
A="${T}/acoplado"
passa "monta 128, 256, 512 e 1024 PETs" prep --dest "${A}"
cp "${T}/saida" "${T}/saida.prep"
passa "não altera a base" bash -c "find '${B}' -type f -exec sha256sum {} + | sort | cmp - '${T}/antes'"
D="${A}/p0512/rep2"
malha() {
  [[ "$(readlink -f "${D}/C1/x1.40962.init.nc")" == "${G}/x1.163842.init.nc" ]] || { echo "link de nome fixo errado"; return 1; }
  [[ "$(cd "${D}/C1" && echo x1.*)" == "x1.163842.graph.info.part.512 x1.163842.init.nc x1.40962.init.nc" ]] ||
    { echo "sobras da malha antiga"; ls "${D}/C1"; return 1; }
  [[ "$(sort -nu "${D}/C1/x1.163842.graph.info.part.512" | wc -l)" == 512 ]]
}
passa "malha nova, link de nome fixo e nada da antiga" malha
configuracao() {
  tem "${D}/C1/namelist.atmosphere" 'config_dt = 300\.0' && tem "${D}/C1/namelist.atmosphere" "'x1.163842.graph" &&
  tem "${D}/C1/streams.atmosphere" 'x163842L55' && tem "${D}/C1/streams.atmosphere" '"x1.163842.init.nc"' &&
  tem "${D}/C1/nuopc.input" '^ *atm_pet_count = 512' && tem "${D}/C1/nuopc.input" '^ *ocn_pet_count = 36' &&
  tem "${D}/C1/nuopc.input" '^ *ice_pet_count = 4' && [[ "$(diff "${B}/nuopc.input" "${D}/C1/nuopc.input" | grep -c '^>')" == 2 ]]
}
passa "namelist, streams e nuopc.input (só as contagens mudam)" configuracao
passa "benchmark.info com os PETs e o passo novos" bash -c "
  for x in atm_pet_count=512 ocn_pet_count=36 ice_pet_count=4 npes_c0=512 npes_c1=552 config_dt=300.0 \
           passos_acoplamento=24 malha=x1.163842; do grep -qx \"\$x\" '${D}/benchmark.info' || { echo \"falta \$x\"; exit 1; }; done"
passa "MOM_IC.nc é cópia, não link" test -f "${D}/C1/MOM_IC.nc" -a ! -L "${D}/C1/MOM_IC.nc"
recusa "recusa 512 + 32 + 4 = 548 PETs" "548 PETs não dividem" prep --dest "${T}/r1" --pets 512 --ocn 32
passa "nada foi criado na recusa" test ! -e "${T}/r1"
passa "aceita 128 + 32 + 4 = 164 PETs" prep --dest "${T}/a2" --pets 128 --ocn 32 --reps 1
passa "grade de troca de 0,5 grau" prep --dest "${T}/t05" --pets 128 --reps 1 --troca 0.5
passa "só exchange_res_deg entra no nuopc.input, dentro de &nuopc_atm" bash -c "
  sed -n '/^&nuopc_atm\$/,/^\//p' '${T}/t05/p0128/rep1/C1/nuopc.input' | grep -qx '  exchange_res_deg = 0.5' &&
  [[ \$(diff '${A}/p0128/rep1/C1/nuopc.input' '${T}/t05/p0128/rep1/C1/nuopc.input' | grep -c '^[<>]') == 1 ]]"
conserv='/^&nuopc_regrid$/,/^\//p'
poe_conserv() {   # poe_conserv DESTINO: uma só &nuopc_regrid, com a rota e o método
  prep --dest "${T}/$1" --pets 128 --reps 1 --troca 0.5 --conservativo &&
  [[ "$(sed -n "${conserv}" "${T}/$1/p0128/rep1/C1/nuopc.input")" == "&nuopc_regrid
  regrid_route(1)   = 'atm2ocn'
  regrid_methods(1) = 'conserve,nearest_stod'
/" ]]; }
passa "rota atm2ocn conservativa, com o grupo vazio na base" poe_conserv c05
cp -a "${B}" "${T}/b6"; sed -i '/^&nuopc_regrid$/,/^\//d' "${T}/b6/nuopc.input"
BASE="${T}/b6" passa "rota atm2ocn conservativa, sem o grupo na base" poe_conserv c06
cp -a "${B}" "${T}/b7"; sed -i "s/^&nuopc_regrid$/&\n  regrid_route(1) = 'ocn2atm'/" "${T}/b7/nuopc.input"
BASE="${T}/b7" recusa "recusa base com rotas em &nuopc_regrid" "já define rotas" prep --dest "${T}/r7" --conservativo
printf "&mom6_output\n  write_import_diag = .true.\n  import_diag_dir = 'diag_import'\n/\n" > "${T}/mom6.nml"
cp -a "${B}" "${T}/b8"; cp "${T}/mom6.nml" "${T}/b8/mom6_output.nml"
BASE="${T}/b8" passa "vegetação a cada 300 s, sem diagnósticos" prep --dest "${T}/v6" --pets 512 --reps 1 \
  --troca 0.5 --conservativo --veg 6:6:0 --dt-coupling 300 --sem-diag
veg_ok() {   # só o que foi pedido muda em relação ao C1 em 0,5 grau
  local n="${T}/v6/p0512/rep1/C1/nuopc.input" i="${T}/v6/p0512/rep1/benchmark.info" x
  [[ "$(diff "${T}/c05/p0128/rep1/C1/nuopc.input" "$n" | sed -n 's/^> *//p' | tr -s ' ' | sort | tr '\n' ';')" == \
"$(printf '%s\n' '' '&nuopc_veg' '/' 'atm_pet_count = 512' 'dt_coupling = 300' 'dt_veg = 0' 'veg_fields_in = 6' \
   'veg_fields_out = 6' 'veg_load = 0' "veg_model = 'synth'" 'write_import_diag = .false.' 'write_netcdf = .false.' | sort | tr '\n' ';')" ]] ||
    { diff "${T}/c05/p0128/rep1/C1/nuopc.input" "$n"; return 1; }
  tem "${T}/v6/p0512/rep1/C1/mom6_output.nml" 'write_import_diag = \.false\.' &&
  for x in dt_coupling=300 passos_acoplamento=288 veg_fields_in=6 veg_fields_out=6 npes_c1=552 config_dt=300.0; do
    tem "$i" "^$x\$" || return 1; done; }
passa "nuopc.input, mom6_output.nml e benchmark.info conferem" veg_ok
recusa "recusa --veg com 21 campos" "de 1 a 20 campos" prep --dest "${T}/r8" --veg 21:6:0
recusa "recusa --dt-coupling de 400 s" "não é múltiplo do passo" prep --dest "${T}/r9" --dt-coupling 400
passa "nada foi criado nessas recusas" test ! -e "${T}/r8" -a ! -e "${T}/r9"
recusa "recusa grade de troca inválida" "360/valor inteiro e par" prep --dest "${T}/r6" --troca 0.7
recusa "recusa destino que já existe" "já existe" prep --dest "${A}"
passa "aceita MOM_layout que o input.nml não cita" grep -q 'MOM: lê MOM_input, MOM_override; divisão automática' "${T}/saida.prep"
cp -a "${B}" "${T}/b2"; sed -i "s/'MOM_input',/'MOM_input', 'MOM_layout',/" "${T}/b2/input.nml"
BASE="${T}/b2" recusa "recusa LAYOUT incompatível em arquivo lido" "MOM_layout: LAYOUT = 2, 2" prep --dest "${T}/r2"
printf '! \343\nLAYOUT = 8, 4\n' > "${T}/b3.txt"; cp -a "${B}" "${T}/b3"; cp "${T}/b3.txt" "${T}/b3/MOM_input"
BASE="${T}/b3" recusa "acha LAYOUT depois de byte que não é UTF-8" "MOM_input: LAYOUT = 8, 4" prep --dest "${T}/r5"
echo '#override LAYOUT = 6, 6' >> "${T}/b2/MOM_override"
BASE="${T}/b2" passa "#override compatível vale mais" prep --dest "${T}/a5" --pets 128 --reps 1
echo '#override MASKTABLE = "mask_table.2.6x6"' >> "${T}/b2/MOM_override"; touch "${T}/b2/INPUT/mask_table.2.6x6"
BASE="${T}/b2" recusa "recusa MASKTABLE em uso" "MASKTABLE = mask_table.2.6x6" prep --dest "${T}/r4"
sed -i '/override/d' "${T}/b2/MOM_override"; cp "${B}/input.nml" "${T}/b2/"
sed -i "s/^\( *dt_coupling *= *\)3600/\1400/" "${T}/b2/nuopc.input"
BASE="${T}/b2" recusa "recusa dt_coupling que não é múltiplo do passo" "não é múltiplo do passo" prep --dest "${T}/r3"

# Comparação com o C0: igual; depois, com uma opção de física diferente.
C="${T}/c0"; mkdir -p "${C}/p0512/rep1"
cp "${D}/C1/namelist.atmosphere" "${D}/C1/streams.atmosphere" "${C}/p0512/rep1/"
igual() {   # igual DIR TEXTO
  prep --dest "${T}/$1" --pets 128 --reps 1 --c0 "${C}" > "${T}/c0.txt" && tem "${T}/c0.txt" "$2"; }
passa "configuração igual à do C0" igual a3 "iguais às do C0"
sed -i "s/00:30:00/00:15:00/" "${C}/p0512/rep1/namelist.atmosphere"
passa "avisa física diferente da do C0" igual a4 "config_radtlw_interval .00:15:00 no C0, 00:30:00 aqui"

# --- 2. regdecomp -------------------------------------------------------------
echo "regdecomp"
if command -v gfortran > /dev/null; then
  { echo 'program t'; echo 'integer :: n'
    echo 'do n = 1, 2200'; echo 'print "(5i6)", n, cpl_regdecomp(n, 360, 180), cpl_regdecomp(n, 180, 155)'
    echo 'end do'; echo 'contains'
    sed -n '/function cpl_regdecomp/,/end function cpl_regdecomp/p' "${RAIZ}/src/coupling/cpl_grids.F90"
    echo 'end program t'; } > "${T}/t.f90"
  fortran_igual() {
    gfortran -ffree-form "${T}/t.f90" -o "${T}/t" && "${T}/t" > "${T}/t.txt" && PYTHONPATH="${E}" python3 - "${T}/t.txt" << 'PY'
import sys
from prepara_acoplado import regdecomp
L = [tuple(map(int, x.split())) for x in open(sys.argv[1])]
assert len(L) == 2200
for n, *v in L:
    assert (*regdecomp(n, 360, 180), *regdecomp(n, 180, 155)) == tuple(v), n
PY
  }
  passa "igual a cpl_regdecomp de 1 a 2200 PETs" fortran_igual
else
  echo "  gfortran ausente: comparação com cpl_regdecomp não feita"
fi

# --- 3. run_esmApp.jaci --check -------------------------------------------------
echo "run_esmApp.jaci --check"
touch "${T}/esmApp"
checa() { (cd "${A}/$1/rep1/C1" && ESMAPP_BIN="${T}/esmApp" COUPLER_ROOT="${RAIZ}" \
           bash "${RAIZ}/run/run_esmApp.jaci" -n "$2" --ppn-atm 128 --check) | tee "${T}/check" | grep -q "$3" || { cat "${T}/check"; return 1; }; }
passa "1024 + 36 + 4: 8 nós de 128, mais 2" checa p1024 1064 \
  'select=8:ncpus=128:mpiprocs=128+1:ncpus=36:mpiprocs=36+1:ncpus=4:mpiprocs=4'
passa "usa a partição nova" grep -q 'x1.163842.graph.info.part.1024' "${T}/check"
passa "128 + 36 + 4: 1 nó de 128, mais 2" checa p0128 168 'select=1:ncpus=128:mpiprocs=128+1:ncpus=36'

# --- 4. roda-c1-perfil.sh ---------------------------------------------------------
# qsub, qstat e sleep fictícios; o .pbs é o do run_esmApp.jaci verdadeiro.
echo "roda-c1-perfil.sh"
mkdir "${T}/pbs"
printf '#!/bin/bash\necho 1.teste\n' > "${T}/pbs/qsub"
printf '#!/bin/bash\necho "    job_state = F"; echo "    Exit_status = 0"\n' > "${T}/pbs/qstat"
printf '#!/bin/bash\n' > "${T}/pbs/sleep"; chmod +x "${T}"/pbs/*
roda() {   # roda DIR [VAR=valor]
  (cd "$1" && env "${@:2}" PATH="${T}/pbs:${PATH}" ESMAPP_BIN="${T}/esmApp" COUPLER_ROOT="${RAIZ}" USER=teste \
    timeout 60 bash "${RAIZ}/tools/benchmark/custo-base/roda-c1-perfil.sh" -n 1064 --ppn-atm 128) > "${T}/roda.txt" 2>&1
  [[ -f "$1/esmApp-integrado.pbs" ]] || { cat "${T}/roda.txt"; return 1; }
}
H="${T}/hybrid"; prep --dest "${H}" --pets 1024 --reps 1 > /dev/null
modo() { roda "${H}/p1024/rep1/C1" FI_CXI_RX_MATCH_MODE=hybrid && grep -qx 'rede_modo=hybrid' "${H}/p1024/rep1/benchmark.info" &&
  awk '/^export FI_CXI_RX_MATCH_MODE=hybrid$/ { a = NR } /^exec bash/ { b = NR } END { exit !(a && a < b) }' \
    "${H}/p1024/rep1/C1/esmApp-integrado.pbs"; }
passa "modo hybrid no .pbs, antes do exec, e no benchmark.info" modo
padrao() { roda "${A}/p1024/rep3/C1" && grep -q ESMF_RUNTIME_PROFILE=ON "${A}/p1024/rep3/C1/esmApp-integrado.pbs" &&
  [[ $(grep -c '^export FI_CXI_RX_MATCH_MODE=hybrid$' "${A}/p1024/rep3/C1/esmApp-integrado.pbs") -eq 1 ]] &&
  grep -qx 'rede_modo=hybrid' "${A}/p1024/rep3/benchmark.info"; }
passa "sem a variável, 1064 PETs usam hybrid" padrao
rede() {   # rede DIR PETS LINHA_ESPERADA [VAR=valor]: o que o --check anuncia
  (cd "$1" && env "${@:4}" ESMAPP_BIN="${T}/esmApp" COUPLER_ROOT="${RAIZ}" \
    bash "${RAIZ}/run/run_esmApp.jaci" -n "$2" --ppn-atm 128 --check) > "${T}/check" 2>&1 && grep -q "REDE *: $3\$" "${T}/check" ||
    { tail -5 "${T}/check"; return 1; }; }
passa "552 PETs ficam no modo padrão" rede "${A}/p0512/rep1/C1" 552 "padrão do sistema"
passa "a variável exportada tem precedência" rede "${A}/p1024/rep2/C1" 1064 software FI_CXI_RX_MATCH_MODE=software
recusa "recusa modo desconhecido" "use hardware, hybrid ou software" env FI_CXI_RX_MATCH_MODE=hibrido \
  bash -c "cd '${A}/p1024/rep2/C1' && bash '${RAIZ}/tools/benchmark/custo-base/roda-c1-perfil.sh' -n 1064"

# --- 5. Extração ----------------------------------------------------------------
# Tempos conhecidos, com m = PETs / 128: trabalho = 288 x 1,5 / m + 2;
# cap = 2 + 6 m, com 2 m de importação e 4 m de exportação.
echo "extrai_acoplado.py"
falsa() {   # falsa PONTO REP PETS [passos]
  local c="${RZ:-${A}}/$1/$2/C1"; mkdir -p "$c/logs"
  python3 - "$c" "$3" "${4:-288}" << 'PY'
import sys
from pathlib import Path
c, p, n = Path(sys.argv[1]), int(sys.argv[2]), int(sys.argv[3])
m = p / 128
with (c / "log.atmosphere.0000.d****.out").open("w") as f:
    for _ in range(n):
        f.write(f" Begin timestep x\n Timing for integration step: {1.5 / m:.7f} s\n")
    f.write("Timing for stream output: 2.0 s\n")
run = n * 1.5 / m + 2 + 2 + 6 * m
t = p + 40
R = [(0, "[ESMF]", t, 1, run + 60), (1, "[ESM] Init 1", t, 1, 40.0), (1, "[ESM] RunPhase1", t, 1, run + 10),
     (2, "[MPAS] RunPhase1", p, 24, run), (3, "ATM:import", p, 24, 2 * m), (3, "ATM:export", p, 24, 4 * m),
     (2, "[OCN] RunPhase1", 36, 24, 75.0), (2, "[ICE] RunPhase1", 4, 24, 6.0), (2, "[MED] RunPhase1", t, 24, 2.7),
     (2, "[MPAS-TO-MED] RunPhase1", t, 24, 0.05)]
s = "  Region  PETs  PEs  Count  Mean (s)  Min (s)  Min PET  Max (s)  Max PET\n"
for d, nome, q, k, x in R:
    s += "  " * (d + 1) + f"{nome}  {q} {q} {k} {x:.4f} {x:.4f} 0 {x:.4f} 0\n"
(c / "ESMF_Profile.summary").write_text(s)
pre = "20270101 120000.000 INFO             PET0000 "
with (c / "logs" / "PET0000.esmApp.log").open("w") as f:
    f.write(pre + "**** Region Timings *******\n" + pre + "  Region  Count  Total (s)  Self (s)  Mean (s)  Min (s)  Max (s)\n")
    for d, nome, q, k, x in R:
        f.write(pre + "  " * (d + 1) + f"{nome}  {k} {x:.4f} 0.0 {x / k:.4f} 0.0 {x:.4f}\n")
PY
}
for p in 128 256 512 1024; do falsa "$(printf 'p%04d' "$p")" rep1 "$p"; done
falsa p0512 rep2 512 100
mkdir -p "${C}/p0512/rep1"
awk 'BEGIN { for (i = 0; i < 288; i++) { print " Begin timestep x"; print " Timing for integration step: 0.375 s" }
             print "   1 total time   120.0   1   0.1 0.1" }' > "${C}/p0512/rep1/log.atmosphere.0000.out"
passa "extrai os quatro pontos" python3 "${E}/extrai_acoplado.py" "${A}" --c0 "${C}"
cp "${T}/saida" "${T}/saida.ext"
passa "descarta rodada com passos a menos" grep -q 'p0512/rep2 descartada: 100 passos' "${T}/saida.ext"
valores() {
  python3 - "${A}/acoplado.json" << 'PY'
import json, sys
j = json.load(open(sys.argv[1]))
q = {p["pets"]: p for p in j["pontos"]}
assert sorted(q) == [128, 256, 512, 1024]
perto = lambda a, b, e=2e-2: abs(a - b) < e or sys.exit(f"{a} != {b}")
for p, r in q.items():
    m = p / 128
    perto(r["cap_s"], 2 + 6 * m); perto(r["importacao_s"], 2 * m); perto(r["exportacao_s"], 4 * m)
    perto(r["cap_medido_sobre_hipotese"], (2 + 6 * m) / (7.5 * m))
    perto(r["final_s_dia"], max(432 / m + 4 + 6 * m, 663 / m) + 11)
    perto(r["run_ocn_s"], 75); perto(r["init_s"], 40)
a, b = j["cap_reta"]
perto(a, 2); perto(b, 6)
perto(q[512]["sobrecusto_s"], 432 / 4 + 4 + 24 + 60 - 120)
assert q[128]["sobrecusto_s"] is None and q[128]["limita_medido"] == "atmosfera"
assert q[1024]["limita_medido"] == "atmosfera" and q[512]["rodadas"] == 1
PY
}
passa "cap, parcelas, reta e janela conferem" valores
RZ="${H}" falsa p1024 rep1 1024
passa "junta o ponto refeito em outro destino" python3 "${E}/extrai_acoplado.py" "${A}" "${H}" --c0 "${C}"
juntou() { tem "${A}/acoplado.md" '1024 PETs: rede no modo `hybrid`' &&
  tem "${A}/acoplado.md" '1024 PETs: as rodadas acima substituem 1 anterior.* modo padrão, com cap de 50,0 s' &&
  [[ "$(grep -c '^| 1024 ' "${A}/acoplado.md")" == 3 ]]; }
passa "mostra o modo da rede e o cap substituído" juntou
cp "${A}/acoplado.md" "${ACOPLADO_MD:-/dev/null}"
mkdir "${T}/so"; cp -r "${T}/a2/p0128" "${T}/a2/acoplado.info" "${T}/so/"
recusa "para se nada rodou" "nenhuma rodada válida" python3 "${E}/extrai_acoplado.py" "${T}/so"

# --- 6. compara_troca.py e mede_rota_oceano.py ----------------------------------
# Campo igual a sin(lat)**2, de média global 1/3; 1 e 0,5 grau; primeiro
# monan2_import só com terra, como nas rodadas de verdade.
echo "compara_troca.py e mede_rota_oceano.py"
if python3 -c 'import numpy, scipy' 2> /dev/null; then
  python3 - "${T}" << 'PY'
import sys
from pathlib import Path
import numpy as np
from scipy.io import netcdf_file
t = Path(sys.argv[1])
def grava(arq, n, campos):
    arq.parent.mkdir(parents=True, exist_ok=True)
    with netcdf_file(str(arq), "w") as nc:
        nc.createDimension("lat", 180 * n); nc.createDimension("lon", 360 * n)
        nc.createVariable("lat", "f8", ("lat",))[:] = (np.arange(180 * n) + 0.5) / n - 90
        nc.createVariable("lon", "f8", ("lon",))[:] = (np.arange(360 * n) + 0.5) / n
        for nome, v in campos.items():
            nc.createVariable(nome, "f4", ("lat", "lon"))[:] = v
for d, n in (("t1", 1), ("t2", 2)):
    lat = np.radians((np.arange(180 * n) + 0.5) / n - 90)[:, None]
    campo = np.repeat(np.sin(lat) ** 2, 360 * n, axis=1); um = np.ones_like(campo)
    for h in (0, 1, 2):
        grava(t / d / "diag_import" / f"mom6_import_2026032{h}_000000.nc", n, {"Foxx_sen": campo, "Sx_omask": um})
        grava(t / d / "diag_import" / f"monan2_import_2026032{h}_000000.nc", 1, {"So_t": um * 0 + (-9.99e20 if h == 0 else 290)
              if n == 1 else np.full((180, 360), -9.99e20 if h == 0 else 291), "Sx_omask": np.full((180, 360), float(h > 0))})
with netcdf_file(str(t / "hgrid.nc"), "w") as nc:      # células de 2 x 1 grau, de -80 a 80
    nc.createDimension("nyp", 321); nc.createDimension("nxp", 361)
    x, y = np.meshgrid(np.linspace(-280, 80, 361), np.linspace(-80, 80, 321))
    for nome, v in (("x", x), ("y", y)):
        nc.createVariable(nome, "f8", ("nyp", "nxp"))[:] = v
PY
  troca_ok() { python3 "${E}/compara_troca.py" "${T}/t1" "${T}/t2" > "${T}/troca.txt" &&
    tem "${T}/troca.txt" 'fora da comparação: monan2_import_20260320_000000.nc$' &&
    tem "${T}/troca.txt" '^### monan2_import: média dos 2 horários' &&
    tem "${T}/troca.txt" '^\| So_t \| 290 \| 291 \| 1 \| 1 \| .* \| 2 \|$' &&
    tem "${T}/troca.txt" '^\| Foxx_sen \| 0\.333[0-9]+ \| 0\.333[0-9]+ \| .* \| 3 \|$' && ! grep -qw nan "${T}/troca.txt"; }
  passa "pula o horário só com terra e não devolve NaN" troca_ok
  rota_ok() { python3 "${E}/mede_rota_oceano.py" "${T}/t1" "${T}/t2" --hgrid "${T}/$1" > "${T}/rota.txt" &&
    [[ $(grep -cE '^\| Foxx_sen \| 0\.323[0-9]* ' "${T}/rota.txt") == 2 ]] && tem "${T}/rota.txt" 'células de mar: 0.00 %'; }
  passa "média na área da célula igual à exata (0,3233)" rota_ok hgrid.nc
  # Costa: terra de 0 a 180 graus (caixas de 0,5), células de 2 graus deslocadas
  # de 0,5: 1/4 de terra na primeira célula de mar de cada costa e fluxo perdido.
  python3 - "${T}" << 'PY'
import sys
import numpy as np
from scipy.io import netcdf_file
t = sys.argv[1]
mar = np.where((np.arange(720) + 0.5) / 2 < 180, 0.0, 1.0)[None, :] * np.ones((360, 1))
import os
os.makedirs(t + "/t3/diag_import")
with netcdf_file(t + "/t3/diag_import/mom6_import_x.nc", "w") as nc:
    nc.createDimension("lat", 360); nc.createDimension("lon", 720)
    nc.createVariable("lat", "f8", ("lat",))[:] = (np.arange(360) + 0.5) / 2 - 90
    nc.createVariable("lon", "f8", ("lon",))[:] = (np.arange(720) + 0.5) / 2
    nc.createVariable("Sx_omask", "f4", ("lat", "lon"))[:] = mar
    for nome, v in dict(Foxx_swnet_vdr=50, Foxx_swnet_vdf=50, Foxx_swnet_idr=50, Foxx_swnet_idf=50,
                        Foxx_lwnet=-60, Foxx_sen=-15, Foxx_evap=-4e-5).items():
        nc.createVariable(nome, "f4", ("lat", "lon"))[:] = np.where(mar > 0.5, v, 9.99e20)
with netcdf_file(t + "/hgrid3.nc", "w") as nc:
    nc.createDimension("nyp", 321); nc.createDimension("nxp", 361)
    x, y = np.meshgrid(np.linspace(0, 360, 361) - 0.5, np.linspace(-80, 80, 321))
    for nome, v in (("x", x), ("y", y)):
        nc.createVariable(nome, "f8", ("nyp", "nxp"))[:] = v
PY
  costa_ok() { python3 "${E}/mede_rota_oceano.py" "${T}/t3" --hgrid "${T}/hgrid3.nc" > "${T}/costa.txt" &&
    tem "${T}/costa.txt" 'mediana 25.0 %, percentil 90 25.0 %, máximo 25.0 %' &&
    tem "${T}/costa.txt" '^\| onda curta \| 200 \| -50 \| -50 \|' &&
    tem "${T}/costa.txt" '^\| calor líquido \| 25 \| -6.25 \| -6.25 \|'; }
  passa "perda na costa pela média na área igual à exata" costa_ok
  nccopy -k nc4 "${T}/hgrid.nc" "${T}/hgrid4.nc"
  passa "lê o ocean_hgrid.nc em NetCDF-4" rota_ok hgrid4.nc
else
  echo "  numpy ou scipy ausente: conferência não feita"
fi

echo
if (( nfalhas )); then echo "${nfalhas} conferência(s) falharam"; exit 1; fi
echo "TUDO OK"
