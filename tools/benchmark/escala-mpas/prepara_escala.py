#!/usr/bin/env python3
"""prepara_escala.py: diretórios do teste de escalabilidade do MONAN-A sozinho.

Parte de um C0 que já rodou (malha de 120 km) e monta, na malha nova, um
diretório por número de PETs e por repetição: DEST/p0512/rep1, por exemplo.
A física e as saídas ficam como no C0 de origem. Mudam só a malha, o passo de
tempo (config_dt), o comprimento de dissipação (config_len_disp) e a duração.

Uso (nó de login, módulos do run/setenv-gnu.bash e cray-python):
  python3 prepara_escala.py --base $BENCH/rep1/C0 --init x1.163842.init.nc \\
      --graph x1.163842.graph.info --exe $EXE_C0 --dest $REF/escala-60km \\
      [--pets 128 256 512 1024] [--reps 3] [--dt 300] [--dx 60000]

Depois, em cada diretório: custo-base/roda-c0-mpas.sh --npes P.

INPE / CGCT / DIMNT, GT Acoplamento de Modelos
"""
import argparse
import re
import shutil
import subprocess
import time
from pathlib import Path
from typing import List, NamedTuple

import mpas_arquivos as ma
from mpas_arquivos import aviso, info, morre, ok

GEN_METIS = Path(__file__).resolve().parents[2] / "atmos" / "gen-metis.bash"
TABELAS = ("*.TBL", "*.DBL", "*_DATA", "*.BIN", "*.bin")
SAIDAS = re.compile(r"^(log\.|MONAN_|diag\.|history\.|restart\.|logs$|c0-mpas\.pbs$|roda-c0|atmosphere_model$)")


def ajusta_namelist(texto: str, a, malha_antiga: str, malha: str) -> str:
    if ma.nml_le(texto, "config_do_restart") == "true":
        morre("a base usa config_do_restart = true; o teste parte do init.nc")
    texto = texto.replace(malha_antiga + ".", malha + ".")
    info(f"config_dt: {ma.nml_le(texto, 'config_dt')} -> {a.dt} s")
    texto = ma.nml_troca(texto, "config_dt", f"{a.dt}.0")
    disp = ma.nml_le(texto, "config_len_disp")
    if disp is None or float(disp.lower().replace("d", "e")) == 0.0:
        info("config_len_disp ausente ou zero: o modelo usa o valor do arquivo da malha")
    else:
        info(f"config_len_disp: {disp} -> {a.dx} m")
        texto = ma.nml_troca(texto, "config_len_disp", f"{a.dx}.0")
    return ma.nml_troca(texto, "config_run_duration", "'1_00:00:00'")


def confere_intervalos(texto: str, streams: List[dict], dt: int) -> None:
    """Todo intervalo tem de ser múltiplo do passo de tempo."""
    usos = [(c, ma.nml_le(texto, c)) for c in ma.nml_chaves(texto) if c.endswith("_interval")]
    usos += [(f'{s["name"]}/{c}', s[c]) for s in streams
             for c in ("input_interval", "output_interval") if c in s]
    ruins = [f"{c} = {v}" for c, v in usos if v and (ma.segundos(v) or 0) % dt]
    if ruins:
        morre(f"intervalos que não são múltiplos de {dt} s: " + "; ".join(ruins))
    ok(f"intervalos da física e das saídas são múltiplos de {dt} s")


# Streams que o MPAS só usa com um pacote ligado, e a opção que o liga: nome,
# valor padrão e teste. Do Registry.xml e de atm_setup_packages, no MONAN-Model
# 01962f0. Opção ausente no namelist: vale o padrão. O 'suite' do
# config_gwdo_scheme nunca vira 'bl_ugwp_gwdo' (mpas_atmphys_control.F).
def _ligado(v: str) -> bool:
    return v.strip(".").lower().startswith("t")


PACOTES = {
    "iau": ("config_IAU_option", "off", lambda v: v != "off"),
    "lbc_in": ("config_apply_lbcs", "false", _ligado),
    "da_state": ("config_jedi_da", "false", _ligado),
    "ugwp_oro_data_in": ("config_gwdo_scheme", "suite", lambda v: v == "bl_ugwp_gwdo"),
    "ugwp_ngw_in": ("config_ngw_scheme", "false", _ligado),
    "diag_ugwp": ("config_ugwp_diags", "false", _ligado),
}


def streams_ativos(nml: str, streams: List[dict]) -> List[dict]:
    """Retira os streams cujo pacote está desligado no namelist."""
    ativos, fora = [], []
    for s in streams:
        if s["name"] in PACOTES:
            chave, padrao, teste = PACOTES[s["name"]]
            valor = ma.nml_le(nml, chave) or padrao
            if not teste(valor):
                fora.append(f'{s["name"]} ({chave} = {valor})')
                continue
        ativos.append(s)
    if fora:
        info("streams com o pacote desligado, que o modelo ignora: " + ", ".join(fora))
    return ativos


def confere_streams(streams: List[dict], init: Path) -> None:
    """Toda entrada ativa tem de existir na malha nova."""
    for s in streams:
        tipo, arq = s.get("type", ""), s.get("filename_template", "")
        intervalo = s.get("input_interval", "none")
        if "input" not in tipo or intervalo == "none" or s["name"] == "restart":
            continue
        if arq != init.name:
            morre(f'o stream "{s["name"]}" lê {arq} (input_interval = {intervalo}), '
                  "que este script não gera; desligue-o no C0 de origem ou crie o arquivo")
    saidas = [f'{s["name"]} ({s["output_interval"]})' for s in streams
              if "output" in s.get("type", "") and s.get("output_interval", "none") != "none"]
    info("saídas ativas, iguais às da base: " + (", ".join(saidas) or "nenhuma"))


def particoes(a, malha: str, entradas: Path) -> None:
    ma.liga(a.graph, entradas / f"{malha}.graph.info")
    for p in a.pets:
        pronta = a.graph.with_name(f"{a.graph.name}.part.{p}")
        if pronta.is_file():
            ma.liga(pronta, entradas / f"{malha}.graph.info.part.{p}")
    r = subprocess.run(["bash", str(GEN_METIS), "--graph", f"{malha}.graph.info",
                        "--parts", " ".join(map(str, a.pets))], cwd=str(entradas))
    if r.returncode != 0:
        morre("gen-metis.bash falhou")
    for p in a.pets:
        linhas = (entradas / f"{malha}.graph.info.part.{p}").read_text().split()
        if len(linhas) != int(malha.split(".")[1]) or len(set(linhas)) != p:
            morre(f"partição de {p} PETs inválida: {len(linhas)} células, {len(set(linhas))} partes")
    ok("partições conferidas: uma linha por célula e nenhuma parte vazia")


class Configuracao(NamedTuple):
    namelist: str
    streams: str
    malha_antiga: str
    malha: str
    celulas: int


def configura_malha(a) -> Configuracao:
    """Confere o init.nc novo contra a base e adapta namelist e streams.
    Serve também ao acoplado (prepara_acoplado.py). Usa a.base, a.init, a.dt
    e a.dx."""
    antigos = sorted(a.base.glob("x1.*.init.nc"))
    if len(antigos) != 1:
        morre(f"esperado um x1.*.init.nc em {a.base}; achados: {len(antigos)}")
    malha_antiga, malha = ma.malha_do_nome(antigos[0]), ma.malha_do_nome(a.init)
    velho, novo = ma.le_cabecalho(antigos[0]), ma.le_cabecalho(a.init)
    n = ma.confere_celulas(a.init, novo, malha)
    for d in ("nVertLevels", "nSoilLevels"):
        if novo.dims.get(d) != velho.dims.get(d):
            morre(f"{d}: {novo.dims.get(d)} na malha nova, {velho.dims.get(d)} na base")
    ok(f"{malha_antiga} -> {malha}: {n} células, {novo.dims.get('nVertLevels')} níveis, como na base")

    streams_txt = (a.base / "streams.atmosphere").read_text().replace(malha_antiga + ".", malha + ".")
    # Nome das saídas do MONAN: MONAN_DIAG_..._x40962L55.nc
    streams_txt = re.sub(rf"(?<=\bx){malha_antiga.split('.')[1]}(?=L\d+\b)", str(n), streams_txt)
    nml = ajusta_namelist((a.base / "namelist.atmosphere").read_text(), a, malha_antiga, malha)
    inicio, xtime = ma.nml_le(nml, "config_start_time"), ma.le_texto(a.init, "xtime")
    if inicio != xtime:
        morre(f"config_start_time = {inicio}, mas o init.nc é de {xtime}")
    ok(f"data inicial: {inicio}")
    streams = streams_ativos(nml, ma.streams_le(streams_txt))
    confere_streams(streams, a.init)
    confere_intervalos(nml, streams, a.dt)
    return Configuracao(nml, streams_txt, malha_antiga, malha, n)


def main() -> None:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--base", type=Path, required=True, help="diretório C0 que já rodou")
    p.add_argument("--init", type=Path, required=True)
    p.add_argument("--graph", type=Path, required=True)
    p.add_argument("--exe", type=Path, required=True, help="atmosphere_model autônomo, em precisão dupla")
    p.add_argument("--dest", type=Path, required=True)
    p.add_argument("--pets", type=int, nargs="+", default=[128, 256, 512, 1024])
    p.add_argument("--reps", type=int, default=3)
    p.add_argument("--dt", type=int, default=300, help="config_dt [s]")
    p.add_argument("--dx", type=int, default=60000, help="config_len_disp [m]")
    a = p.parse_args()
    for f in (a.base, a.init, a.graph, a.exe):
        if not f.exists():
            morre(f"{f} não existe")
    if a.dest.exists():
        morre(f"{a.dest} já existe; use outro --dest")
    if 86400 % a.dt:
        morre("--dt tem de dividir 86400 s")

    print("\n== Conferência das entradas ==")
    nml, streams_txt, malha_antiga, malha, n = configura_malha(a)

    print("\n== Partições ==")
    a.dest.mkdir(parents=True)
    dest = a.dest.resolve()
    entradas = dest / "entradas"
    entradas.mkdir()
    particoes(a, malha, entradas)

    print("\n== Diretórios ==")
    tabelas = sorted({f for g in TABELAS for f in a.base.glob(g)})
    listas = sorted(a.base.glob("stream_list.atmosphere.*"))
    for pets in a.pets:
        for r in range(1, a.reps + 1):
            d = dest / f"p{pets:04d}" / f"rep{r}"
            d.mkdir(parents=True)
            (d / "namelist.atmosphere").write_text(nml)
            (d / "streams.atmosphere").write_text(streams_txt)
            for f in listas:
                shutil.copy(str(f), str(d / f.name))
            for f in tabelas:
                ma.liga(f, d / f.name)
            ma.liga(a.init, d / a.init.name)
            parte = f"{malha}.graph.info.part.{pets}"
            ma.liga(entradas / parte, d / parte)
            ma.liga(a.exe, d / "atmosphere_model")
        ok(f"p{pets:04d}: {a.reps} repetição(ões), {n / pets:.0f} células por PET")
    usados = {f.name for f in tabelas + listas} | {"namelist.atmosphere", "streams.atmosphere"}
    fora = [f.name for f in sorted(a.base.iterdir()) if f.name not in usados
            and not SAIDAS.match(f.name) and not f.name.startswith(malha_antiga)]
    if fora:
        aviso("arquivos da base não levados (só o acoplado deve usá-los): " + ", ".join(fora))

    (dest / "escala.info").write_text(
        f"# Gerado por prepara_escala.py em {time.strftime('%Y-%m-%d %H:%M:%S')}\n"
        f"base={a.base.resolve()}\ninit={a.init.resolve()}\nexe={a.exe.resolve()}\n"
        f"malha={malha}\ncelulas={n}\nconfig_dt={a.dt}\npassos={86400 // a.dt}\n")
    roda = Path(__file__).resolve().parents[1] / "custo-base" / "roda-c0-mpas.sh"
    piloto = 512 if 512 in a.pets else a.pets[-1]
    print(f"\nPiloto:\n   cd {dest}/p{piloto:04d}/rep1 && bash {roda} --npes {piloto}")


if __name__ == "__main__":
    main()
