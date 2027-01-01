#!/usr/bin/env python3
"""gera_gfs_wps.py: arquivo intermediário do WPS a partir da análise do GFS.

Cria o arquivo <PREFIXO>:<AAAA-MM-DD_HH> que o init_atmosphere_model lê. O
prefixo e a data vêm dos atributos do init.nc de referência. Roda o
ungrib.exe do WPS (um processo, no nó de login) e confere o resultado.

Uso (run/setenv-gnu.bash e cray-python carregados):
  python3 gera_gfs_wps.py gera --ref-init x1.40962.init.nc \\
      --grib gfs.t00z.pgrb2.0p25.f000 --wps DIR_DO_WPS --dest DIR
  python3 gera_gfs_wps.py confere --ref-init x1.40962.init.nc --arquivo DIR/GFS:...

DIR_DO_WPS tem ungrib.exe e ungrib/Variable_Tables/Vtable.GFS; se estiverem
noutro lugar, use --ungrib e --vtable.

INPE / CGCT / DIMNT, GT Acoplamento de Modelos
"""
import argparse
import os
import subprocess
from pathlib import Path
from typing import Tuple

import mpas_arquivos as ma
from mpas_arquivos import aviso, morre, ok

CAMPOS = ("TT", "UU", "VV", "RH", "PSFC", "PMSL", "SKINTEMP", "SOILHGT", "LANDSEA",
          "ST000010", "ST010040", "ST040100", "ST100200",
          "SM000010", "SM010040", "SM040100", "SM100200")
# A Vtable.GFS grava a altura geopotencial como HGT; o init_atmosphere_model a
# converte em GHT na leitura (mpas_init_atm_read_met.F). Os dois nomes servem.
ALTURA = ("GHT", "HGT")
SEM_ERRO_FATAL = ("SEAICE", "SNOW", "SNOWH")


def prefixo_e_data(ref: ma.Cabecalho) -> Tuple[str, str]:
    def texto(chave: str) -> str:
        v = ref.atributos.get(chave, "").strip('"').strip()
        if not v:
            morre(f"{chave} ausente nos atributos da referência")
        return v
    return Path(texto("config_met_prefix")).name, texto("config_start_time")


def confere_grib(arq: Path, data: str) -> None:
    """Edição 2, data de referência e fim do arquivo (baixado por inteiro)."""
    with arq.open("rb") as f:
        ini = f.read(40)
        f.seek(-4, 2)
        fim = f.read()
    if ini[:4] != b"GRIB" or ini[7] != 2:
        morre(f"{arq} não é GRIB2")
    if fim != b"7777":
        morre(f"{arq} está incompleto; baixe de novo")
    # Seção 1 começa no octeto 17: ano (2 octetos), mês, dia e hora em 13 a 17.
    grib = f"{int.from_bytes(ini[28:30], 'big'):04d}-{ini[30]:02d}-{ini[31]:02d}_{ini[32]:02d}"
    if grib != data[:13]:
        morre(f"{arq.name} é de {grib}; a referência é de {data[:13]}")
    ok(f"GRIB2 completo, de {grib}")


def confere(arq: Path, ref: ma.Cabecalho, data: str) -> None:
    campos = ma.le_intermediario(arq)
    datas = {c.data[:13] for c in campos}
    if datas != {data[:13].replace("T", "_")}:
        morre(f"{arq.name}: datas {sorted(datas)}, esperada {data[:13]}")
    nomes = {c.nome for c in campos}
    faltam = [c for c in CAMPOS if c not in nomes]
    if not nomes & set(ALTURA):
        faltam.append(" ou ".join(ALTURA))
    if faltam:
        morre(f"{arq.name}: campos ausentes: {', '.join(faltam)}")
    poucos = [c for c in SEM_ERRO_FATAL if c not in nomes]
    if poucos:
        aviso("campos opcionais ausentes: " + ", ".join(poucos))
    tt = next(c for c in campos if c.nome == "TT")
    niveis = ma.niveis_intermediario(campos)
    ok(f"{arq.name}: {len(campos)} campos, grade {tt.nx} x {tt.ny}, {niveis} níveis")
    nfg = int(ref.atributos.get("config_nfglevels", "0"))
    if nfg < niveis:
        aviso(f"config_nfglevels = {nfg} na referência; gera_init_malha.py usará {niveis}")
    else:
        ok(f"config_nfglevels = {nfg} na referência comporta os {niveis} níveis")


def gera(a, ref: ma.Cabecalho, prefixo: str, data: str) -> None:
    exe = a.ungrib or a.wps / "ungrib.exe"
    vtable = a.vtable or a.wps / "ungrib" / "Variable_Tables" / "Vtable.GFS"
    for f in (exe, vtable, a.grib):
        if not f.is_file():
            morre(f"{f} não existe")
    if not os.access(str(exe), os.X_OK):
        morre(f"{exe} não é executável")
    saida = a.dest / f"{prefixo}:{data[:13]}"
    if saida.exists():
        morre(f"{saida} já existe; use a ação confere ou outro --dest")
    confere_grib(a.grib, data)
    a.dest.mkdir(parents=True, exist_ok=True)
    for nome, alvo in (("Vtable", vtable), ("GRIBFILE.AAA", a.grib)):
        elo = a.dest / nome
        if elo.is_symlink():
            elo.unlink()
        ma.liga(alvo, elo)
    (a.dest / "namelist.wps").write_text(f"""&share
 wrf_core = 'ARW',
 max_dom = 1,
 start_date = '{data}',
 end_date   = '{data}',
 interval_seconds = 21600,
/

&ungrib
 out_format = 'WPS',
 prefix = '{prefixo}',
/
""")
    print(f"   rodando {exe} ...", flush=True)
    with (a.dest / "ungrib_saida.log").open("w") as log:
        rc = subprocess.run([str(exe.resolve())], cwd=str(a.dest), stdout=log,
                            stderr=subprocess.STDOUT).returncode
    if rc != 0 or not saida.is_file():
        morre(f"o ungrib falhou (rc={rc}); ver {a.dest}/ungrib_saida.log")
    confere(saida, ref, data)
    print(f"\nPronto. Na etapa init do gera_init_malha.py, use --met {a.dest}")


def main() -> None:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("acao", choices=("gera", "confere"))
    p.add_argument("--ref-init", type=Path, required=True)
    p.add_argument("--grib", type=Path)
    p.add_argument("--wps", type=Path)
    p.add_argument("--ungrib", type=Path)
    p.add_argument("--vtable", type=Path)
    p.add_argument("--dest", type=Path)
    p.add_argument("--arquivo", type=Path)
    a = p.parse_args()
    if not a.ref_init.is_file():
        morre(f"{a.ref_init} não existe")
    ref = ma.le_cabecalho(a.ref_init)
    prefixo, data = prefixo_e_data(ref)
    if a.acao == "confere":
        if a.arquivo is None or not a.arquivo.is_file():
            morre("--arquivo é obrigatório e deve existir")
        confere(a.arquivo, ref, data)
        return
    if a.grib is None or a.dest is None or (a.wps is None and (a.ungrib is None or a.vtable is None)):
        morre("a ação gera pede --grib, --dest e --wps (ou --ungrib e --vtable)")
    gera(a, ref, prefixo, data)


if __name__ == "__main__":
    main()
