#!/usr/bin/env python3
"""gera_init_malha.py: condição inicial do MONAN-A em outra malha.

Monta o diretório que gera x1.<N>.init.nc na malha nova com a mesma
configuração do init.nc que já roda. O MPAS grava as opções do namelist como
atributos globais do NetCDF; o script lê esses atributos no arquivo de
referência e os copia para o namelist.init_atmosphere modelo, criado na
compilação do init_atmosphere_model.

Uso (nó de login, módulos do run/setenv-gnu.bash e cray-python):
  # 1. só se não houver x1.<N>.static.nc (1 processo, pode levar horas)
  python3 gera_init_malha.py static --ref-init x1.40962.init.nc \\
      --entrada x1.163842.grid.nc --modelo DIR_MONAN --geog WPS_GEOG --dest DIR
  # 2. condição inicial
  python3 gera_init_malha.py init --ref-init x1.40962.init.nc \\
      --entrada x1.163842.static.nc --graph x1.163842.graph.info \\
      --modelo DIR_MONAN --met DIR_WPS --dest DIR
  # 3. depois do job, a conferência contra a referência
  python3 gera_init_malha.py confere --ref-init x1.40962.init.nc \\
      --entrada DIR/x1.163842.init.nc

O script não submete o job: mostra o qsub no fim.

INPE / CGCT / DIMNT, GT Acoplamento de Modelos
"""
import argparse
import subprocess
from pathlib import Path

import mpas_arquivos as ma
from mpas_arquivos import aviso, info, morre, ok

GEN_METIS = Path(__file__).resolve().parents[2] / "atmos" / "gen-metis.bash"
ETAPAS = ("config_static_interp", "config_native_gwd_static", "config_vertical_grid",
          "config_met_interp")
LIGADAS = {"static": ETAPAS[:2], "init": ETAPAS[2:]}
# Opções que dependem da malha ou da etapa: não vêm da referência.
NAO_COPIAR = set(ETAPAS) | {"config_block_decomp_file_prefix", "config_geog_data_path",
                            "config_met_prefix", "config_sfc_prefix",
                            "config_pio_num_iotasks", "config_pio_stride"}


def acha_modelo(raiz: Path, nome: str) -> Path:
    for c in (raiz / nome, raiz / "default_inputs" / nome):
        if c.is_file():
            return c
    morre(f"{nome} não encontrado em {raiz} nem em {raiz}/default_inputs; "
          "ele é criado na compilação com CORE=init_atmosphere")


def monta_namelist(a, ref: ma.Cabecalho, malha: str) -> str:
    texto = acha_modelo(a.modelo, "namelist.init_atmosphere").read_text()
    if not any(k.startswith("config_") for k in ref.atributos):
        morre(f"{a.ref_init} não tem os atributos config_*; "
              "use o namelist.init_atmosphere original da malha de referência")
    copiadas, faltam = 0, []
    for chave in ma.nml_chaves(texto):
        if chave in NAO_COPIAR:
            continue
        if chave in ref.atributos:
            texto = ma.nml_troca(texto, chave, ma.valor_fortran(ref.atributos[chave]))
            copiadas += 1
        else:
            faltam.append(chave)
    ok(f"{copiadas} opções copiadas dos atributos de {a.ref_init.name}")
    if faltam:
        aviso("sem valor na referência, ficam com o padrão do modelo: " + ", ".join(faltam))
    for chave in ETAPAS:
        texto = ma.nml_troca(texto, chave, "true" if chave in LIGADAS[a.etapa] else "false")
    return ma.nml_troca(texto, "config_block_decomp_file_prefix", f"'{malha}.graph.info.part.'")


def liga_met(a, ref: ma.Cabecalho, texto: str) -> str:
    """Liga os arquivos intermediários do WPS e grava os prefixos."""
    data = (ma.nml_le(texto, "config_start_time") or "")[:13]   # AAAA-MM-DD_HH
    usos = ["config_met_prefix"]
    if ma.nml_le(texto, "config_input_sst") == "true":
        usos.append("config_sfc_prefix")
    for chave in usos:
        original = ref.atributos.get(chave, '""').strip('"').strip()
        if not original:
            morre(f"{chave} ausente nos atributos da referência")
        prefixo = Path(original).name
        achados = sorted(a.met.glob(f"{prefixo}:{data}*"))
        if not achados:
            morre(f"{a.met}/{prefixo}:{data}* não existe (na referência, {chave} = '{original}')")
        for f in achados:
            if not (a.dest / f.name).exists():
                ma.liga(f, a.dest / f.name)
        texto = ma.nml_troca(texto, chave, f"'{prefixo}'")
        ok(f"{chave}: {achados[0].name}")
        if chave == "config_met_prefix":
            niveis = ma.niveis_intermediario(ma.le_intermediario(achados[0]))
            if int(ma.nml_le(texto, "config_nfglevels") or 0) < niveis:
                aviso(f"config_nfglevels sobe para {niveis}, os níveis de {achados[0].name}")
                texto = ma.nml_troca(texto, "config_nfglevels", str(niveis))
    return texto


def escreve_pbs(a, exe: Path) -> Path:
    nos = -(-a.npes // 128)
    por_no = min(a.npes, 128)
    pbs = a.dest / f"{a.etapa}.pbs"
    pbs.write_text(f"""#!/bin/bash
#PBS -N mpas-{a.etapa}
#PBS -q {a.queue}
#PBS -l select={nos}:ncpus={por_no}:mpiprocs={por_no}
#PBS -l place=scatter:excl
#PBS -l walltime={a.walltime}
#PBS -j oe
#PBS -o {a.dest}/{a.etapa}_run.log

cd {a.dest} || exit 1
{ma.MODULOS}
export OMP_NUM_THREADS=1
MPIEXEC=""
for c in $(which -a mpiexec 2>/dev/null); do
  case "$c" in */pals/*) MPIEXEC="$c"; break ;; esac
done
[[ -n "$MPIEXEC" ]] || {{ echo "ERRO: mpiexec do PALS não encontrado"; exit 127; }}
"$MPIEXEC" -n {a.npes} {exe}
rc=$?
echo "rc=$rc"
exit $rc
""")
    return pbs


def prepara(a) -> None:
    malha = ma.malha_do_nome(a.entrada)
    ma.confere_celulas(a.entrada, ma.le_cabecalho(a.entrada), malha)
    ref = ma.le_cabecalho(a.ref_init)
    exe = (a.modelo / "init_atmosphere_model").resolve()
    if not exe.is_file():
        morre(f"{exe} não encontrado")
    if a.dest.exists():
        morre(f"{a.dest} já existe; use outro --dest")
    if a.etapa == "static":
        a.npes = 1   # exigência do MPAS para a etapa estática
    texto = monta_namelist(a, ref, malha)
    a.dest.mkdir(parents=True)
    a.dest = a.dest.resolve()
    ma.liga(a.entrada, a.dest / a.entrada.name)

    if a.etapa == "static":
        texto = ma.nml_troca(texto, "config_geog_data_path", f"'{a.geog.resolve()}/'")
        info(f"na referência, config_geog_data_path = {ref.atributos.get('config_geog_data_path')}")
    else:
        texto = liga_met(a, ref, texto)
        if a.npes > 1:
            grafo = a.dest / f"{malha}.graph.info"
            ma.liga(a.graph, grafo)
            r = subprocess.run(["bash", str(GEN_METIS), "--graph", grafo.name,
                                "--parts", str(a.npes)], cwd=str(a.dest))
            if r.returncode != 0:
                morre("gen-metis.bash falhou")
    saida = f"{malha}.{a.etapa}.nc"
    streams = acha_modelo(a.modelo, "streams.init_atmosphere").read_text()
    streams = ma.streams_troca(streams, "input", "filename_template", a.entrada.name)
    streams = ma.streams_troca(streams, "output", "filename_template", saida)
    (a.dest / "namelist.init_atmosphere").write_text(texto)
    (a.dest / "streams.init_atmosphere").write_text(streams)
    pbs = escreve_pbs(a, exe)
    ok(f"diretório montado: {a.dest}")
    print(f"\nConfira {a.dest}/namelist.init_atmosphere e submeta:\n   qsub {pbs}")
    print(f"Saída esperada: {a.dest}/{saida}")


def confere(a) -> None:
    """Compara o init.nc novo com o da referência: níveis, data e variáveis."""
    malha = ma.malha_do_nome(a.entrada)
    novo, ref = ma.le_cabecalho(a.entrada), ma.le_cabecalho(a.ref_init)
    falhas = 0

    def linha(rotulo: str, x, y) -> None:
        nonlocal falhas
        if x == y:
            ok(f"{rotulo}: {x}")
        else:
            falhas += 1
            print(f"   FALHOU  {rotulo}: {x}, na referência {y}")

    ok(f"nCells = {ma.confere_celulas(a.entrada, novo, malha)}")
    for d in ("nVertLevels", "nSoilLevels"):
        linha(d, novo.dims.get(d), ref.dims.get(d))
    for v in ("xtime", "mminlu"):
        if v in ref.variaveis and v in novo.variaveis:
            linha(v, ma.le_texto(a.entrada, v), ma.le_texto(a.ref_init, v))
    faltam = sorted(ref.variaveis - novo.variaveis)
    linha("variáveis ausentes", ", ".join(faltam) or "nenhuma", "nenhuma")
    sobram = sorted(novo.variaveis - ref.variaveis)
    if sobram:
        info("variáveis só no arquivo novo: " + ", ".join(sobram))
    if falhas:
        morre(f"{falhas} diferença(s); resolva antes de rodar o modelo")
    print("\nCondição inicial compatível com a referência.")


def main() -> None:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("etapa", choices=("static", "init", "confere"))
    p.add_argument("--ref-init", type=Path, required=True, help="init.nc da malha que já roda")
    p.add_argument("--entrada", type=Path, required=True, help="grid.nc, static.nc ou init.nc novo, conforme a etapa")
    p.add_argument("--graph", type=Path, help="x1.<N>.graph.info (etapa init)")
    p.add_argument("--modelo", type=Path, help="diretório do MONAN-Model com o init_atmosphere_model")
    p.add_argument("--met", type=Path, help="diretório dos arquivos intermediários do WPS (etapa init)")
    p.add_argument("--geog", type=Path, help="diretório WPS_GEOG (etapa static)")
    p.add_argument("--dest", type=Path)
    p.add_argument("--npes", type=int, default=64)
    p.add_argument("--queue", default="pesqextra")
    p.add_argument("--walltime", default=None)
    a = p.parse_args()
    exige = {"static": ("modelo", "geog", "dest"), "init": ("modelo", "met", "graph", "dest"), "confere": ()}
    for nome in exige[a.etapa]:
        if getattr(a, nome) is None:
            morre(f"--{nome} é obrigatório na etapa {a.etapa}")
    for f in (a.ref_init, a.entrada, a.graph, a.modelo, a.met, a.geog):
        if f is not None and not f.exists():
            morre(f"{f} não existe")
    a.walltime = a.walltime or ("08:00:00" if a.etapa == "static" else "01:00:00")
    confere(a) if a.etapa == "confere" else prepara(a)


if __name__ == "__main__":
    main()
