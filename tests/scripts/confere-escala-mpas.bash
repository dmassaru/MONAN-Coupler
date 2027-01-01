#!/usr/bin/env bash
# =============================================================================
# confere-escala-mpas.bash: os scripts de tools/benchmark/escala-mpas, do
# preparo à extração, sem a Jaci.
# INPE / CGCT / DIMNT, GT para Acoplamento de Modelos
#
# Usa malhas fictícias (642 e 2562 células), feitas com ncgen, e substitutos
# de qsub, qstat, mpiexec e dos dois executáveis do MPAS. Confere:
#   0. gera_gfs_wps.py: com um ungrib.exe fictício, gera, confere e recusa;
#   1. gera_init_malha.py: opções copiadas dos atributos do init.nc, etapas,
#      ligação do arquivo do WPS e a conferência (aceita e recusa);
#   2. prepara_escala.py: namelist, streams, partições e as recusas;
#   3. custo-base/roda-c0-mpas.sh: número de nós e de ranks por nó;
#   4. extrai_escala.py: aceleração e eficiência de tempos conhecidos.
#
# Precisa de ncgen, ncdump (netcdf-bin) e gpmetis (metis).
# Uso (na raiz do repositório): tests/scripts/confere-escala-mpas.bash
# Código de saída: 0 se tudo confere; 1 se algo falhou; 2 erro de preparo.
# =============================================================================
set -uo pipefail

RAIZ=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
E="${RAIZ}/tools/benchmark/escala-mpas"
RODA="${RAIZ}/tools/benchmark/custo-base/roda-c0-mpas.sh"
for c in ncgen ncdump gpmetis; do
  command -v "$c" > /dev/null || { echo "ERRO: $c não encontrado" >&2; exit 2; }
done
T=$(mktemp -d); trap 'rm -rf "${T}"' EXIT
export PYTHONDONTWRITEBYTECODE=1
nfalhas=0
passa()  { if "${@:2}" > "${T}/saida" 2>&1; then printf '  %-58s OK\n' "$1"
           else printf '  %-58s FALHOU\n' "$1"; sed 's/^/      /' "${T}/saida"; nfalhas=$((nfalhas + 1)); fi; }
recusa() { if "${@:3}" > "${T}/saida" 2>&1; then printf '  %-58s FALHOU (aceitou)\n' "$1"; nfalhas=$((nfalhas + 1))
           elif grep -q -- "$2" "${T}/saida"; then printf '  %-58s OK\n' "$1"
           else printf '  %-58s FALHOU (outra causa)\n' "$1"; sed 's/^/      /' "${T}/saida"; nfalhas=$((nfalhas + 1)); fi; }

# --- Entradas fictícias ------------------------------------------------------
init_nc() {   # init_nc ARQUIVO CELULAS NIVEIS [variável extra]
  ncgen -o "$1" << CDL
netcdf x {
dimensions: nCells = $2 ; nVertLevels = $3 ; nSoilLevels = 4 ; StrLen = 64 ; Time = UNLIMITED ;
variables: char xtime(Time, StrLen) ; char mminlu(StrLen) ; double theta(nCells) ;${4:-}
  :config_init_case = 7 ; :config_start_time = "2026-03-29_00:00:00" ; :config_ztop = 30000. ;
  :config_nvertlevels = $3 ; :config_nfglevels = 2 ; :config_met_prefix = "/velho/FILE" ; :config_input_sst = "NO" ;
  :config_met_interp = "YES" ; :config_blend_bdy_terrain = "NO" ; :config_static_interp = "NO" ;
data: xtime = "2026-03-29_00:00:00" ; mminlu = "MODIFIED_IGBP_MODIS_NOAH" ;
}
CDL
}
grafo() {     # grafo CELULAS: um anel
  awk -v n="$1" 'BEGIN { print n, n; for (i = 1; i <= n; i++) print (i > 1 ? i - 1 : n), (i < n ? i + 1 : 1) }'
}
B="${T}/base"; M="${T}/modelo"; mkdir -p "${B}/logs" "${M}/default_inputs" "${T}/met" "${T}/pals"
init_nc "${B}/x1.642.init.nc" 642 55
init_nc "${T}/x1.2562.static.nc" 2562 55
init_nc "${T}/x1.2562.init.nc" 2562 55
grafo 2562 > "${T}/x1.2562.graph.info"
touch "${B}/VEGPARM.TBL" "${B}/RRTMG_SW_DATA.DBL" "${B}/MOM_input"
echo xtime > "${B}/stream_list.atmosphere.output"
cat > "${B}/namelist.atmosphere" << 'NML'
&nhyd_model
    config_dt = 600.0   ! passo
    config_start_time = '2026-03-29_00:00:00'
    config_run_duration = '2_00:00:00'
    config_len_disp = 120000.0
/
&restart
    config_do_restart = false
/
&decomposition
    config_block_decomp_file_prefix = 'x1.642.graph.info.part.'
/
&physics
    config_radtlw_interval = '00:30:00'
    config_sst_update = false
/
NML
cat > "${B}/streams.atmosphere" << 'XML'
<streams>
<immutable_stream name="input" type="input" filename_template="x1.642.init.nc" input_interval="initial_only" />
<stream name="diagnostics" type="output" filename_template="MONAN_DIAG_G_MOD_GFS_2026032900_$Y$M$D$h.$m.$s.x642L55.nc" output_interval="3:00:00" >
    <file name="stream_list.atmosphere.output"/>
</stream>
<immutable_stream name="iau" type="input" filename_template="x1.642.AmB.$Y-$M-$D_$h.$m.$s.nc" input_interval="initial_only" />
<immutable_stream name="lbc_in" type="input" filename_template="lbc.$Y-$M-$D_$h.$m.$s.nc" input_interval="3:00:00" />
<immutable_stream name="da_state" type="input;output" filename_template="mpasout.$Y.nc" input_interval="initial_only" output_interval="0_06:00:00" />
<immutable_stream name="ugwp_oro_data_in" type="input" filename_template="x1.642.ugwp_oro_data.nc" input_interval="initial_only" />
<immutable_stream name="ugwp_ngw_in" type="input" filename_template="ugwp_limb_tau.nc" input_interval="initial_only" />
<stream name="surface" type="input" filename_template="x1.642.sfc_update.nc" input_interval="none" >
</stream>
</streams>
XML
cat > "${M}/namelist.init_atmosphere" << 'NML'
&nhyd_model
    config_init_case = 7
    config_start_time = '2010-10-23_00:00:00'
/
&dimensions
    config_nvertlevels = 41
    config_nfglevels = 38
/
&data_sources
    config_geog_data_path = '/glade/geog/'
    config_met_prefix = 'CFSR'
    config_sfc_prefix = 'SST'
/
&vertical_grid
    config_ztop = 20000.0
    config_blend_bdy_terrain = true
/
&preproc_stages
    config_static_interp = true
    config_native_gwd_static = true
    config_vertical_grid = true
    config_met_interp = true
    config_input_sst = true
/
&decomposition
    config_block_decomp_file_prefix = 'x1.40962.graph.info.part.'
/
NML
cat > "${M}/default_inputs/streams.init_atmosphere" << 'XML'
<streams>
<immutable_stream name="input"
                  type="input"
                  filename_template="x1.40962.static.nc"
                  input_interval="initial_only" />
<immutable_stream name="output" type="output" filename_template="x1.40962.init.nc" output_interval="initial_only" />
</streams>
XML
touch "${M}/init_atmosphere_model"

# --- Substitutos do PBS e do modelo -------------------------------------------
cat > "${T}/pals/mpiexec" << 'SH'
#!/bin/bash
echo "$2" > npes.txt; shift 2; exec "$@"
SH
cat > "${T}/pals/qsub" << 'SH'
#!/bin/bash
module() { :; }; export -f module
echo no1 > "$PWD/nodefile"; export PBS_NODEFILE="$PWD/nodefile"
log=$(sed -n 's/^#PBS -o //p' "$1"); bash "$1" > "$log" 2>&1; echo 1.teste
SH
printf '#!/bin/bash\n' > "${T}/pals/qstat"
# Tempo por passo = 100/P + 0,1 s, 288 passos: aceleração conhecida.
cat > "${T}/atmosphere_model" << 'SH'
#!/bin/bash
awk -v p="$(cat npes.txt)" -v n="${PASSOS_FALSOS:-288}" 'BEGIN {
  t = 100 / p + 0.1
  for (i = 0; i < n; i++) { print " Begin timestep x"; printf " Timing for integration step: %.6f s\n", t }
  print " Timing for stream output: 2.0 s"
  printf "   1 total time   %.5f   1   0.1 0.1\n", 288 * t + 12 }' > log.atmosphere.0000.out
SH
chmod +x "${T}"/pals/* "${T}/atmosphere_model"
export PATH="${T}/pals:${PATH}" POLL=0

# --- 0. gera_gfs_wps.py -------------------------------------------------------
echo "gera_gfs_wps.py"
W="${T}/wps"; mkdir -p "${W}/ungrib/Variable_Tables"; touch "${W}/ungrib/Variable_Tables/Vtable.GFS"
cat > "${W}/ungrib.exe" << 'PY'
#!/usr/bin/env python3
import re, struct
n = open("namelist.wps").read()
data = re.search(r"start_date = '([^']*)'", n).group(1)
prefixo = re.search(r"prefix = '([^']*)'", n).group(1)
assert open("GRIBFILE.AAA", "rb").read(4) == b"GRIB"; open("Vtable").close()
r = lambda b: struct.pack(">i", len(b)) + b + struct.pack(">i", len(b))
sup = "PSFC PMSL SKINTEMP SOILHGT LANDSEA SEAICE SNOW SNOWH ST000010 ST010040 ST040100 ST100200 SM000010 SM010040 SM040100 SM100200".split()
campos = [(c, v) for v in (200100., 100000., 50000.) for c in ("TT", "UU", "VV", "RH")]
import os
altura = os.environ.get("ALTURA_FALSA", "HGT")   # nome gravado pela Vtable.GFS
campos += [(altura, v) for v in (100000., 50000.)] + [(c, 200100.) for c in sup]
with open(f"{prefixo}:{data[:13]}", "wb") as f:
    for c, v in campos:
        t = lambda s, k: s.encode().ljust(k)
        f.write(r(struct.pack(">i", 5)))
        f.write(r(struct.pack(">24sf32s9s25s46sf3i", t(data, 24), 0., t("GFS", 32), t(c, 9), t("", 25), t("", 46), v, 4, 3, 0)))
        f.write(r(b"0" * 28) + r(b"0" * 4) + r(b"0" * 48))
PY
chmod +x "${W}/ungrib.exe"
grib() { python3 -c "import sys
b = b'GRIB' + bytes([0, 0, 0, 2]) + bytes(20) + (2026).to_bytes(2, 'big') + bytes([3, $2, 0]) + bytes(20) + b'$3'
open(sys.argv[1], 'wb').write(b)" "$1"; }
grib "${T}/bom.grib2" 29 7777; grib "${T}/dia.grib2" 30 7777; grib "${T}/corte.grib2" 29 xxxx
gfs() { python3 "${E}/gera_gfs_wps.py" "$@" --ref-init "${B}/x1.642.init.nc"; }
passa "gera FILE:2026-03-29_00 (prefixo da referência)" gfs gera --grib "${T}/bom.grib2" --wps "${W}" --dest "${T}/met"
passa "confere o arquivo gerado" gfs confere --arquivo "${T}/met/FILE:2026-03-29_00"
cp "${T}/saida" "${T}/saida.gfs"
passa "avisa config_nfglevels menor que os níveis" grep -q 'usará 3' "${T}/saida.gfs"
passa "aceita a altura como GHT" env ALTURA_FALSA=GHT python3 "${E}/gera_gfs_wps.py" gera \
      --ref-init "${B}/x1.642.init.nc" --grib "${T}/bom.grib2" --wps "${W}" --dest "${T}/mg"
recusa "recusa arquivo sem altura" "GHT ou HGT" env ALTURA_FALSA=XXX python3 "${E}/gera_gfs_wps.py" gera \
       --ref-init "${B}/x1.642.init.nc" --grib "${T}/bom.grib2" --wps "${W}" --dest "${T}/mx"
recusa "recusa GRIB de outra data" "2026-03-30" gfs gera --grib "${T}/dia.grib2" --wps "${W}" --dest "${T}/m2"
recusa "recusa GRIB incompleto" "incompleto" gfs gera --grib "${T}/corte.grib2" --wps "${W}" --dest "${T}/m3"
head -c 900 "${T}/met/FILE:2026-03-29_00" > "${T}/cortado"
recusa "recusa arquivo intermediário cortado" "completo" gfs confere --arquivo "${T}/cortado"

# --- 1. gera_init_malha.py ----------------------------------------------------
echo "gera_init_malha.py"
gera() { python3 "${E}/gera_init_malha.py" "$@" --ref-init "${B}/x1.642.init.nc"; }
I="${T}/ic"
passa "monta a etapa init" gera init --entrada "${T}/x1.2562.static.nc" --graph "${T}/x1.2562.graph.info" \
      --modelo "${M}" --met "${T}/met" --npes 4 --dest "${I}"
tem() { grep -qE "$2" "$1" || { echo "ausente em $1: $2"; return 1; }; }
nml_init() {
  local n="${I}/namelist.init_atmosphere"
  tem "$n" "config_nvertlevels = 55$" && tem "$n" "config_nfglevels = 3$" && tem "$n" "config_ztop = 30000\.$" &&
  tem "$n" "config_start_time = '2026-03-29_00:00:00'" && tem "$n" "config_met_prefix = 'FILE'" &&
  tem "$n" "config_static_interp = false" && tem "$n" "config_native_gwd_static = false" &&
  tem "$n" "config_vertical_grid = true" && tem "$n" "config_input_sst = false" &&
  tem "$n" "config_blend_bdy_terrain = false" && tem "$n" "'x1.2562.graph.info.part.'"
}
passa "opções vêm da referência; etapas certas" nml_init
passa "streams: entrada estática, saída init" bash -c \
  "grep -q x1.2562.static.nc '${I}/streams.init_atmosphere' && grep -q x1.2562.init.nc '${I}/streams.init_atmosphere' && ! grep -q 40962 '${I}/streams.init_atmosphere'"
passa "arquivo do WPS e partição ligados" test -e "${I}/FILE:2026-03-29_00" -a -s "${I}/x1.2562.graph.info.part.4"
mkdir "${T}/vazio"
recusa "recusa sem o arquivo do WPS" "não existe" gera init --entrada "${T}/x1.2562.static.nc" \
       --graph "${T}/x1.2562.graph.info" --modelo "${M}" --met "${T}/vazio" --dest "${T}/ic2"
passa "monta a etapa static (1 processo)" gera static --entrada "${T}/x1.2562.static.nc" --modelo "${M}" \
      --geog "${T}/met" --dest "${T}/st"
passa "etapa static: select=1:ncpus=1" grep -q 'select=1:ncpus=1:mpiprocs=1$' "${T}/st/static.pbs"
passa "confere: aceita init compatível" gera confere --entrada "${T}/x1.2562.init.nc"
mkdir "${T}/ruim"; init_nc "${T}/ruim/x1.2562.init.nc" 2562 41
recusa "confere: recusa outro número de níveis" "nVertLevels: 41" gera confere --entrada "${T}/ruim/x1.2562.init.nc"
init_nc "${T}/ref2.nc" 642 55 " double soilcomp(nCells) ;"
recusa "confere: recusa variável ausente" "soilcomp" python3 "${E}/gera_init_malha.py" confere \
       --ref-init "${T}/ref2.nc" --entrada "${T}/x1.2562.init.nc"

# --- 2. prepara_escala.py -----------------------------------------------------
echo "prepara_escala.py"
prep() { python3 "${E}/prepara_escala.py" --base "${B}" --init "${T}/x1.2562.init.nc" \
         --graph "${T}/x1.2562.graph.info" --exe "${T}/atmosphere_model" "$@"; }
S="${T}/escala"
passa "monta 128, 256 e 512 PETs" prep --pets 128 256 512 --reps 1 --dest "${S}"
cp "${T}/saida" "${T}/saida.prep"
passa "avisa o que não levou (MOM_input)" grep -q MOM_input "${T}/saida.prep"
passa "ignora streams de pacotes desligados (padrões do Registry)" \
      grep -qE 'iau .*lbc_in .*da_state .*ugwp_oro_data_in .*ugwp_ngw_in ' "${T}/saida.prep"
D="${S}/p0512/rep1"
nml_atm() {
  local n="${D}/namelist.atmosphere"
  tem "$n" "config_dt = 300\.0   ! passo" && tem "$n" "config_len_disp = 60000\.0" &&
  tem "$n" "config_run_duration = '1_00:00:00'" && tem "$n" "'x1.2562.graph.info.part.'" &&
  tem "${D}/streams.atmosphere" "x1.2562.init.nc" && tem "${D}/streams.atmosphere" '2026032900_.*\.x2562L55\.nc' && ! grep -q 'x1\.642\.' "$n" "${D}/streams.atmosphere"
}
passa "namelist e streams na malha nova" nml_atm
passa "base intocada" grep -q "config_dt = 600.0" "${B}/namelist.atmosphere"
recusa "recusa intervalo que não é múltiplo do passo" "não são múltiplos" prep --dt 675 --pets 8 --dest "${T}/e2"
recusa "recusa init.nc com outros níveis" "nVertLevels" python3 "${E}/prepara_escala.py" --base "${B}" \
       --init "${T}/ruim/x1.2562.init.nc" --graph "${T}/x1.2562.graph.info" --exe "${T}/atmosphere_model" --dest "${T}/e3"
cp -r "${B}" "${T}/base2"; sed -i '/name="surface"/s/input_interval="none"/input_interval="24:00:00"/' "${T}/base2/streams.atmosphere"
recusa "recusa stream de superfície ativo sem arquivo" "surface" python3 "${E}/prepara_escala.py" --base "${T}/base2" \
       --init "${T}/x1.2562.init.nc" --graph "${T}/x1.2562.graph.info" --exe "${T}/atmosphere_model" --dest "${T}/e4"

# Pacote ligado no namelist: o stream volta a exigir o arquivo.
liga_pacote() {   # liga_pacote STREAM OPÇÃO VALOR
  local b="${T}/base-$1"
  cp -r "${B}" "$b"; sed -i "s|^&physics|\&physics\n    $2 = $3|" "$b/namelist.atmosphere"
  recusa "recusa $1 com $2 = $3" "o stream \"$1\" lê" python3 "${E}/prepara_escala.py" --base "$b" \
         --init "${T}/x1.2562.init.nc" --graph "${T}/x1.2562.graph.info" --exe "${T}/atmosphere_model" --dest "${T}/e-$1"
}
liga_pacote iau config_IAU_option "'on'"
liga_pacote lbc_in config_apply_lbcs true
liga_pacote da_state config_jedi_da .true.
liga_pacote ugwp_oro_data_in config_gwdo_scheme "'bl_ugwp_gwdo'"
liga_pacote ugwp_ngw_in config_ngw_scheme T

# --- 3. roda-c0-mpas.sh -------------------------------------------------------
echo "roda-c0-mpas.sh"
roda() { (cd "${S}/$1/rep1" && bash "${RODA}" --npes "$2"); }
passa "roda com 128 PETs" roda p0128 128
passa "roda com 256 PETs" roda p0256 256
passa "roda com 512 PETs" roda p0512 512
passa "128 PETs: 1 nó de 128, como antes" grep -qx '#PBS -l select=1:ncpus=128:mpiprocs=128' "${S}/p0128/rep1/c0-mpas.pbs"
passa "512 PETs: 4 nós de 128" grep -qx '#PBS -l select=4:ncpus=128:mpiprocs=128' "${D}/c0-mpas.pbs"
recusa "recusa 200 PETs (não é múltiplo de 128)" "múltiplo" roda p0512 200

# --- 4. extrai_escala.py ------------------------------------------------------
echo "extrai_escala.py"
passa "extrai" python3 "${E}/extrai_escala.py" "${S}"
valores() {
  python3 - "${S}/escala.json" << 'PY'
import json, sys
q = {p["pets"]: p for p in json.load(open(sys.argv[1]))["pontos"]}
t = {p: 288 * (100 / p + 0.1) + 2 for p in (128, 256, 512)}
for p in t:
    assert abs(q[p]["trabalho_s"] - t[p]) < 1e-3, (p, q[p]["trabalho_s"], t[p])
    assert abs(q[p]["eficiencia"] - t[128] * 128 / (t[p] * p)) < 1e-4
    assert abs(q[p]["fora_do_laco_s"] - 10) < 1e-3
m = 4
esperado = 6900 / (max(t[512] + 7.5 * m, 663 / m) + 11)
assert abs(q[512]["dias_2h"] - esperado) < 1e-2
PY
}
cp "${S}/escala.md" "${ESCALA_MD:-/dev/null}"
passa "tempos, eficiência e dias em 2 h conferem" valores
prep --pets 128 --reps 1 --dest "${T}/curta" > /dev/null
(cd "${T}/curta/p0128/rep1" && PASSOS_FALSOS=100 bash "${RODA}" --npes 128 > /dev/null 2>&1)
recusa "descarta rodada com passos a menos" "100 passos, esperados 288" python3 "${E}/extrai_escala.py" "${T}/curta"

echo
if (( nfalhas )); then echo "${nfalhas} conferência(s) falharam"; exit 1; fi
echo "TUDO OK"
