#!/usr/bin/env python3
"""prepara_acoplado.py: diretórios do teste acoplado (C1) com a atmosfera numa
malha mais fina e o oceano e o gelo na grade atual.

Parte de um experimento acoplado que já roda (malha de 120 km) e monta um
diretório por número de PETs da atmosfera e por repetição, por exemplo
DEST/p0512/rep1/C1, com um benchmark.info ao lado, como o
custo-base/prepara-experimentos.sh, que faz a cópia. Mudam a malha, o passo de
tempo da atmosfera e a divisão de PETs do nuopc.input. O objetivo é medir o
custo do cap da atmosfera com mais PETs (extrai_acoplado.py).

Uso (nó de login, módulos do run/setenv-gnu.bash e cray-python):
  python3 prepara_acoplado.py --base $REF/exp/bench164-base \\
      --init x1.163842.init.nc --graph x1.163842.graph.info \\
      --dest $REF/acoplado-60km [--c0 $REF/escala-60km] \\
      [--pets 128 256 512 1024] [--ocn 36] [--ice 4] [--reps 3] [--dt 300] \\
      [--troca 0.5] [--conservativo] [--dt-coupling S] [--veg IDA:VOLTA:CARGA] [--sem-diag]

--veg liga a vegetação sintética (C2), como no prepara-experimentos.sh.
--sem-diag desliga os arquivos de diagnóstico do acoplador: com trocas
frequentes, eles pesam mais que a troca. A rodada deixa de servir para a
comparação bit a bit desses arquivos.

Dois cuidados, lidos no código do acoplador:
  - O cap abre a malha por um nome fixo, x1.40962.init.nc, qualquer que seja a
    malha (mesh_filename_for_bootstrap, em mpas_atm_setup.F90). Por isso cada
    C1 tem um link com esse nome que aponta para o init.nc NOVO.
  - O mediador divide as grades em todos os PETs por cpl_regdecomp
    (cpl_grids.F90). Um total com um fator primo grande (548 = 4 x 137) não
    divide a grade do oceano; o script o recusa.

INPE / CGCT / DIMNT, GT Acoplamento de Modelos
"""
import argparse
import math
import re
import subprocess
import time
from pathlib import Path
from typing import Dict, List, Optional, Tuple

import mpas_arquivos as ma
from mpas_arquivos import aviso, info, morre, ok
from prepara_escala import configura_malha, particoes

CUSTO_BASE = Path(__file__).resolve().parents[1] / "custo-base"
NOME_FIXO = "x1.40962.init.nc"     # mpas_atm_setup.F90
GRADE_TROCA = (360, 180)           # malha de fluxo do cap e do mediador
# Chaves em que o C0 e o C1 podem diferir: no acoplado, a janela vem do
# nuopc.input.
SO_JANELA = {"config_start_time", "config_run_duration", "config_stop_time"}


def regdecomp(pets: int, nx: int, ny: int) -> Tuple[int, int]:
    """Cópia de cpl_regdecomp (src/coupling/cpl_grids.F90): colunas e linhas."""
    for n in range(max(1, int(math.sqrt(pets))), 0, -1):
        if pets % n == 0 and n <= ny and pets // n <= nx // 2:
            return pets // n, n
    return pets, 1


def confere_decomposicao(atm: int, total: int, grade_ocn: Tuple[int, int]) -> None:
    for nome, pets, (nx, ny) in (("cap da atmosfera", atm, GRADE_TROCA),
                                 ("atmosfera no mediador", total, GRADE_TROCA),
                                 ("oceano no mediador", total, grade_ocn)):
        col, lin = regdecomp(pets, nx, ny)
        if col > nx // 2 or lin > ny:
            morre(f"{pets} PETs não dividem a grade {nx} x {ny} ({nome}): ficariam "
                  f"{col} x {lin} blocos. Mude --ocn ou --ice para o total ter fatores menores")


# ---------------------------------------------------------------------------
# nuopc.input
# ---------------------------------------------------------------------------
def _re_grupo(grupo: str):
    return re.compile(rf"(^[ \t]*&{grupo}\b.*?^[ \t]*(?:/|&end)[ \t]*(?:!.*)?$)", re.M | re.S | re.I)


def nuopc_le(texto: str, grupo: str, chave: str) -> str:
    m = _re_grupo(grupo).search(texto)
    valor = ma.nml_le(m.group(1), chave) if m else None
    if valor is None:
        morre(f"nuopc.input: {chave} ausente em &{grupo}")
    return valor


def nuopc_troca(texto: str, grupo: str, chave: str, valor: str) -> str:
    m = _re_grupo(grupo).search(texto)
    if not m:
        morre(f"nuopc.input: grupo &{grupo} ausente")
    return texto[:m.start()] + ma.nml_troca(m.group(1), chave, valor) + texto[m.end():]


def nuopc_poe_troca(texto: str, res: float) -> str:
    """Resolução da grade de troca, exchange_res_deg de &nuopc_atm [grau]. O
    Fortran aceita de 0,25 a 1 grau com 360/res inteiro e par; um executável
    anterior à chave para na leitura, e não roda em 1 grau sem avisar."""
    pontos = 360.0 / res if res > 0 else 0.0
    if not 0.25 <= res <= 1.0 or abs(pontos - round(pontos)) >= 0.01 or round(pontos) % 2:
        morre(f"--troca {res:g}: use de 0.25 a 1.0, com 360/valor inteiro e par")
    m = _re_grupo("nuopc_atm").search(texto)
    if not m:
        morre("nuopc.input: grupo &nuopc_atm ausente")
    if ma.nml_le(m.group(1), "exchange_res_deg"):
        return nuopc_troca(texto, "nuopc_atm", "exchange_res_deg", f"{res:g}")
    inicio = re.search(r"^\s*&nuopc_atm\b[^\n]*\n", texto, re.M | re.I)
    if not inicio:
        morre("nuopc.input: &nuopc_atm tem de ficar sozinho na linha")
    return texto[:inicio.end()] + f"  exchange_res_deg = {res:g}\n" + texto[inicio.end():]


def nuopc_poe_conservativo(texto: str) -> str:
    """Rota atm2ocn pela média na área de cada célula do oceano, em &nuopc_regrid,
    com o vizinho mais próximo de reserva. Só aceita o grupo vazio ou ausente:
    outra troca de esquema na base não deve sumir sem aviso."""
    grupo = ("&nuopc_regrid\n  regrid_route(1)   = 'atm2ocn'\n"
             "  regrid_methods(1) = 'conserve,nearest_stod'\n/\n")
    if not re.search(r"^\s*&nuopc_regrid\b", texto, re.M | re.I):
        return texto.rstrip("\n") + "\n\n" + grupo
    novo, n = re.subn(r"^[ \t]*&nuopc_regrid[ \t]*\n(?:[ \t]*(?:![^\n]*)?\n)*[ \t]*/[^\n]*\n?",
                      lambda _: grupo, texto, flags=re.M | re.I)
    if n != 1:
        morre("--conservativo: a base já define rotas em &nuopc_regrid")
    return novo


def nuopc_ajusta(texto: str, a) -> str:
    """As opções da linha de comando, menos os PETs, a vegetação e o intervalo
    de troca, que são do prepara-experimentos.sh."""
    if a.troca is not None:
        texto = nuopc_poe_troca(texto, a.troca)
    if a.conservativo:
        texto = nuopc_poe_conservativo(texto)
    if a.sem_diag:
        texto = nuopc_troca(texto, "nuopc_netcdf", "write_netcdf", ".false.")
        texto = nuopc_troca(texto, "nuopc_docn", "write_import_diag", ".false.")
    return texto


def confere_veg(veg: str) -> None:
    """Mesma regra do prepara-experimentos.sh, antes de criar o destino."""
    m = re.fullmatch(r"(\d+):(\d+):(\d+)", veg)
    if not m or not all(1 <= int(n) <= 20 for n in m.groups()[:2]):
        morre(f"--veg {veg}: use IDA:VOLTA:CARGA, de 1 a 20 campos em cada sentido (ex.: 6:6:0)")


def confere_nuopc(texto: str, dt: int, troca: Optional[int] = None) -> None:
    if nuopc_le(texto, "nuopc_petlayout", "coupling_mode").lower() != "concurrent":
        morre("nuopc.input: o teste exige coupling_mode = 'concurrent'")
    dias = [time.mktime(time.strptime(nuopc_le(texto, "nuopc_driver", c), "%Y-%m-%d"))
            for c in ("start_date", "stop_date")]
    if round((dias[1] - dias[0]) / 86400) != 1:
        morre("nuopc.input: o teste supõe 1 dia entre start_date e stop_date")
    troca = troca or int(float(nuopc_le(texto, "nuopc_driver", "dt_coupling")))
    if troca % dt or 86400 % troca:
        morre(f"dt_coupling = {troca} s não é múltiplo do passo da atmosfera, {dt} s, "
              "ou não divide o dia")
    ok(f"concorrente, 1 dia, troca a cada {troca} s ({troca // dt} passos da atmosfera)")


def grade_oceano(base: Path, nuopc: str) -> Tuple[int, int]:
    """Pontos T do MOM6: metade do supergrid."""
    m = _re_grupo("nuopc_ocn").search(nuopc)
    nome = (ma.nml_le(m.group(1), "mesh_ocn") if m else None) or "INPUT/ocean_hgrid.nc"
    if not (base / nome).is_file():
        morre(f"{base / nome} não existe")
    dims = ma.le_cabecalho(base / nome).dims
    if "nx" not in dims or "ny" not in dims:
        morre(f"{nome}: dimensões nx e ny ausentes; não é o supergrid do MOM6")
    return dims["nx"] // 2, dims["ny"] // 2


def arquivos_de_parametros(base: Path, modelo: str) -> List[Path]:
    """Os arquivos que o MOM6 (ou o SIS2) lê: parameter_filename do input.nml.
    Um MOM_layout fora dessa lista não tem efeito, e pode ser só uma sobra."""
    nml = base / "input.nml"
    if not nml.is_file():
        morre(f"{nml} não existe")
    texto = re.sub(r"!.*", "", nml.read_text(errors="replace"))
    # Até o próximo grupo: a barra final pode estar na linha do último nome.
    m = re.search(rf"&{modelo}_input_nml\b([^&]*)", texto, re.I)
    v = re.search(r"parameter_filename\s*=\s*((?:['\"][^'\"]*['\"][\s,]*)+)", m.group(1), re.I) if m else None
    nomes = [n.strip() for n in re.findall(r"['\"]([^'\"]*)['\"]", v.group(1))] if v else []
    nomes = [n for n in nomes if n]
    if not nomes:
        morre(f"input.nml: parameter_filename ausente em &{modelo}_input_nml")
    for n in nomes:
        if not (base / n).is_file():
            morre(f"input.nml: o {modelo} lê {n}, que não existe na base")
    return [base / n for n in nomes]


def valores_efetivos(arquivos: List[Path], chave: str) -> List[Tuple[str, str]]:
    """(arquivo, valor) das definições que valem: as #override, se houver;
    senão, as demais. Linhas comentadas não contam."""
    comuns, trocas = [], []
    for arq in arquivos:
        for over, valor in re.findall(rf"^[ \t]*(#override[ \t]+)?{chave}[ \t]*=[ \t]*([^!\n]*)",
                                      arq.read_text(errors="replace"), re.M):
            (trocas if over else comuns).append((arq.name, valor.strip()))
    return trocas or comuns


def confere_layout(base: Path, contagem: Dict[str, int]) -> None:
    """LAYOUT e MASKTABLE que o oceano e o gelo usam têm de servir aos PETs."""
    def par(valor: str) -> Tuple[int, int]:
        n = [int(x) for x in re.findall(r"\d+", valor)]
        return (n[0], n[1]) if len(n) == 2 else (0, 0)

    for modelo, pets in contagem.items():
        arquivos = arquivos_de_parametros(base, modelo)
        fixo = False
        for nome, valor in valores_efetivos(arquivos, "LAYOUT"):
            a, b = par(valor)
            if a * b not in (0, pets):
                morre(f"{nome}: LAYOUT = {a}, {b} não serve para {pets} PETs do {modelo}")
            fixo = fixo or a * b > 0
        for nome, valor in valores_efetivos(arquivos, "MASKTABLE"):
            tabela = valor.strip("'\" ")
            if tabela and (base / "INPUT" / tabela).is_file():
                morre(f"{nome}: MASKTABLE = {tabela} vale só para outro número de PETs do {modelo}")
        for nome, valor in valores_efetivos(arquivos, "IO_LAYOUT"):
            if max(par(valor)) > 1:
                aviso(f"{nome}: IO_LAYOUT = {valor} tem de dividir a decomposição de {pets} PETs do {modelo}")
        ok(f"{modelo}: lê {', '.join(f.name for f in arquivos)}; divisão "
           f"{'fixa' if fixo else 'automática'} para {pets} PETs")


# ---------------------------------------------------------------------------
# Comparação com o C0 da mesma malha
# ---------------------------------------------------------------------------
def _sem_caminho(v) -> str:
    return str(v).strip("'\" ").lower()


def compara_com_c0(c0: Path, nml: str, streams: str) -> None:
    """C1 - C0 só isola o acoplamento se a física e as saídas forem iguais."""
    achados = sorted(c0.glob("p*/rep*/namelist.atmosphere"))
    if not achados:
        morre(f"{c0} não tem p*/rep*/namelist.atmosphere")
    d = achados[0].parent
    outro = achados[0].read_text()
    chaves = (set(ma.nml_chaves(nml)) | set(ma.nml_chaves(outro))) - SO_JANELA
    difere = [f"{c} ({ma.nml_le(outro, c)} no C0, {ma.nml_le(nml, c)} aqui)" for c in sorted(chaves)
              if _sem_caminho(ma.nml_le(nml, c)) != _sem_caminho(ma.nml_le(outro, c))]
    s1 = {s["name"]: s for s in ma.streams_le(streams)}
    s0 = {s["name"]: s for s in ma.streams_le((d / "streams.atmosphere").read_text())}
    difere += [f'stream "{n}"' for n in sorted(set(s0) | set(s1)) if s0.get(n) != s1.get(n)]
    if difere:
        aviso("diferente do C0 da mesma malha, e por isso C1 - C0 não isola o acoplamento: "
              + "; ".join(difere))
    else:
        ok(f"física e saídas iguais às do C0 ({d.parent.name}/{d.name})")


# ---------------------------------------------------------------------------
def monta(a, cfg, entradas: Path, atm: int, d: Path) -> None:
    """Um experimento: a cópia do prepara-experimentos.sh, com a malha trocada."""
    extras = (["--dt-coupling", str(a.dt_coupling)] if a.dt_coupling else []) + (["--veg", a.veg] if a.veg else [])
    r = subprocess.run(["bash", str(CUSTO_BASE / "prepara-experimentos.sh"), "--base", str(a.base),
                        "--dest", str(d), "--sem-c0", *extras], stdout=subprocess.PIPE,
                       stderr=subprocess.STDOUT, universal_newlines=True)
    if r.returncode != 0:
        morre(f"prepara-experimentos.sh falhou em {d}:\n{r.stdout}")
    c1 = d / "C1"
    # Nada da malha antiga pode sobrar: o run_esmApp.jaci aceita o primeiro
    # x1.*.graph.info.part.N que achar.
    for f in c1.glob("x1.*"):
        f.unlink()
    ma.liga(a.init, c1 / a.init.name)
    if a.init.name != NOME_FIXO:
        ma.liga(a.init, c1 / NOME_FIXO)
    parte = f"{cfg.malha}.graph.info.part.{atm}"
    ma.liga(entradas / parte, c1 / parte)
    (c1 / "namelist.atmosphere").write_text(cfg.namelist)
    (c1 / "streams.atmosphere").write_text(cfg.streams)
    nuopc = nuopc_ajusta((c1 / "nuopc.input").read_text(), a)
    mom6 = c1 / "mom6_output.nml"
    if a.sem_diag and mom6.is_file():      # sem o arquivo, a escrita já é desligada
        mom6.write_text(nuopc_troca(mom6.read_text(), "mom6_output", "write_import_diag", ".false."))
    pets = {"atm_pet_count": atm, "ocn_pet_count": a.ocn, "ice_pet_count": a.ice}
    for chave, n in pets.items():
        nuopc = nuopc_troca(nuopc, "nuopc_petlayout", chave, str(n))
    (c1 / "nuopc.input").write_text(nuopc)

    novos = {**pets, "npes_c0": atm, "npes_c1": sum(pets.values()), "config_dt": f"{a.dt}.0"}
    info_txt = (d / "benchmark.info").read_text()
    for chave, valor in novos.items():
        info_txt, n = re.subn(rf"^{chave}=.*$", f"{chave}={valor}", info_txt, flags=re.M)
        if n != 1:
            morre(f"benchmark.info: {chave} aparece {n} vezes")
    (d / "benchmark.info").write_text(info_txt + f"malha={cfg.malha}\ncelulas={cfg.celulas}\n")


def main() -> None:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--base", type=Path, required=True, help="experimento acoplado limpo, que já roda")
    p.add_argument("--init", type=Path, required=True)
    p.add_argument("--graph", type=Path, required=True)
    p.add_argument("--dest", type=Path, required=True)
    p.add_argument("--c0", type=Path, help="rodadas do prepara_escala.py, para comparar a configuração")
    p.add_argument("--pets", type=int, nargs="+", default=[128, 256, 512, 1024], help="PETs da atmosfera")
    p.add_argument("--ocn", type=int, default=36)
    p.add_argument("--ice", type=int, default=4)
    p.add_argument("--reps", type=int, default=3)
    p.add_argument("--dt", type=int, default=300, help="config_dt [s]")
    p.add_argument("--dx", type=int, default=60000, help="config_len_disp [m], se a base o define")
    p.add_argument("--conservativo", action="store_true",
                   help="rota atm2ocn pela média na área de cada célula do oceano (&nuopc_regrid)")
    p.add_argument("--troca", type=float, help="resolução da grade de troca [grau], ex.: 0.5; "
                   "sem ela, vale a da base (1 grau)")
    p.add_argument("--dt-coupling", type=int, help="intervalo de troca [s]; sem ele, vale o da base")
    p.add_argument("--veg", help="liga a vegetação sintética: IDA:VOLTA:CARGA, ex.: 6:6:0")
    p.add_argument("--sem-diag", action="store_true",
                   help="desliga diag_export, monan2_import e mom6_import")
    a = p.parse_args()
    for f in (a.base, a.init, a.graph, *([a.c0] if a.c0 else [])):
        if not f.exists():
            morre(f"{f} não existe")
    if a.dest.exists():
        morre(f"{a.dest} já existe; use outro --dest")
    if 86400 % a.dt:
        morre("--dt tem de dividir 86400 s")

    print("\n== Conferência das entradas ==")
    cfg = configura_malha(a)
    nuopc = (a.base / "nuopc.input").read_text()
    confere_nuopc(nuopc, a.dt, a.dt_coupling)
    nuopc = nuopc_ajusta(nuopc, a)
    if a.troca is not None:
        ok(f"grade de troca de {a.troca:g} grau (exchange_res_deg)")
    if a.conservativo:
        ok("rota atm2ocn conservativa (&nuopc_regrid)")
    if a.veg:
        confere_veg(a.veg)
        ok(f"vegetação sintética, {a.veg} (campos de ida, de volta e carga)")
    if a.sem_diag:
        ok("diagnósticos do acoplador desligados")
    if a.c0:
        compara_com_c0(a.c0, cfg.namelist, cfg.streams)

    print("\n== Divisão de PETs ==")
    grade = grade_oceano(a.base, nuopc)
    confere_layout(a.base, {"MOM": a.ocn, "SIS": a.ice})
    for atm in a.pets:
        total = atm + a.ocn + a.ice
        confere_decomposicao(atm, total, grade)
        ok(f"{atm} + {a.ocn} + {a.ice} = {total}: a grade do oceano ({grade[0]} x {grade[1]}) "
           "fica em {} x {} blocos no mediador".format(*regdecomp(total, *grade)))

    print("\n== Partições ==")
    a.dest.mkdir(parents=True)
    dest = a.dest.resolve()
    entradas = dest / "entradas"
    entradas.mkdir()
    particoes(a, cfg.malha, entradas)

    print("\n== Diretórios ==")
    for atm in a.pets:
        for r in range(1, a.reps + 1):
            monta(a, cfg, entradas, atm, dest / f"p{atm:04d}" / f"rep{r}")
        ok(f"p{atm:04d}: {a.reps} repetição(ões), {cfg.celulas / atm:.0f} células por PET")
    info(f"{NOME_FIXO} em cada C1 é um link para {a.init.name}: o cap abre a malha por esse nome")

    (dest / "acoplado.info").write_text(
        f"# Gerado por prepara_acoplado.py em {time.strftime('%Y-%m-%d %H:%M:%S')}\n"
        f"base={a.base.resolve()}\ninit={a.init.resolve()}\nmalha={cfg.malha}\n"
        f"celulas={cfg.celulas}\nconfig_dt={a.dt}\npassos={86400 // a.dt}\n"
        f"ocn={a.ocn}\nice={a.ice}\n")
    piloto: List[int] = [q for q in a.pets if q == 512] or a.pets[-1:]
    print(f"\nPiloto:\n   cd {dest}/p{piloto[0]:04d}/rep1/C1\n"
          f"   bash {CUSTO_BASE}/roda-c1-perfil.sh -n {piloto[0] + a.ocn + a.ice} --ppn-atm 128")


if __name__ == "__main__":
    main()
