#!/usr/bin/env python3
"""extrai_custo_veg.py: custo da vegetação sintética (C2) no acoplador.

INPE / CGCT / DIMNT, GT Acoplamento de Modelos.
MONAN-A 2.0 (MPAS 8.3.1) x MOM6 + SIS2, NUOPC/ESMF 8.9.1.

Compara experimentos C2 montados por prepara-experimentos.sh --veg, com
números de campos e cargas diferentes, e responde às três perguntas do C2:

  1. quanto custa acrescentar o componente ao acoplador, sem carga e com
     carga;
  2. se o custo do cap da atmosfera cresce em proporção ao número de campos;
  3. o que muda no tempo total quando o oceano deixa de ser o mais lento.

De cada experimento lê o ESMF_Profile.summary e o custo_base.json, gravado
antes por extrai_custo_base.py. As medidas, por troca:

  importação no cap   região ATM:veg_import. Conta o tempo do PET mais RÁPIDO:
                      os outros chegam antes do PET 0, que ainda grava o
                      diagnóstico monan2_import, e a espera por ele não é
                      custo da vegetação.
  exportação no cap   região ATM:veg_export, tempo do PET mais lento.
  conectores          transferência (acréscimo no caminho crítico, de
                      extrai_custo_base.py)
  carga               região VEG:load, tempo do PET mais lento

O ajuste T(n) = a + b n, por mínimos quadrados sobre os experimentos com o
mesmo dt_coupling, separa a parte fixa (a) da que cresce com o número de
campos (b, o custo de um campo por troca). O custo é proporcional se a é
desprezível diante de b n.

Uso (no nó de login; python3 >= 3.7: module load cray-python):
  python3 extrai_custo_veg.py [--ref BENCH_C1 ...] [--saida DIR] BENCH_C2 ...
    BENCH_C2   diretórios criados com --veg, já extraídos
    --ref      diretórios de C1 sem vegetação, com o mesmo binário (média
               quando há mais de um com o mesmo dt_coupling)
    --saida    onde gravar custo_veg.md e custo_veg.json (padrão: .)

Código de saída: 0; 1 se falta algum arquivo.
"""
from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path
from typing import Dict, List, Optional, Tuple

from extrai_custo_base import fmt, le_perfil_esmf

VERSAO = "0.1"


class ErroDados(Exception):
    pass


def regiao(regs, nome: str, coluna: str) -> Tuple[float, float]:
    """(tempo, chamadas) da região, somando as ocorrências."""
    achadas = [r for r in regs if r.nome == nome]
    return (sum(r.valores[coluna] for r in achadas), sum(r.valores["Count"] for r in achadas))


def le_base(bench: Path) -> Dict:
    js = bench / "custo_base.json"
    if not js.is_file():
        raise ErroDados(f"{js} não encontrado; rode antes extrai_custo_base.py --bench {bench}")
    return json.loads(js.read_text())


def le_referencia(benchs: List[Path]) -> Dict[int, float]:
    """Tempo total de C1 sem vegetação para cada dt_coupling (média)."""
    grupos: Dict[int, List[float]] = {}
    for b in benchs:
        d = le_base(b)
        if int(d["benchmark_info"].get("veg_fields_in", 0)):
            raise ErroDados(f"{b}: a referência (--ref) tem a vegetação ligada")
        grupos.setdefault(int(d["benchmark_info"]["dt_coupling"]), []).append(
            d["decomposicao"]["parede_c1_s"])
    return {dt: sum(v) / len(v) for dt, v in grupos.items()}


def le_experimento(bench: Path) -> Dict:
    d = le_base(bench)
    info = d["benchmark_info"]
    n_in, n_out = int(info.get("veg_fields_in", 0)), int(info.get("veg_fields_out", 0))
    if not n_in:
        raise ErroDados(f"{bench}: benchmark.info sem vegetação (use --ref para o C1)")
    _cols, regs = le_perfil_esmf(Path(d["perfil"]) if Path(d["perfil"]).is_file()
                                 else bench / "C1" / "ESMF_Profile.summary")
    imp_min, n_imp = regiao(regs, "ATM:veg_import", "Min (s)")
    imp_max, _ = regiao(regs, "ATM:veg_import", "Max (s)")
    exp_max, n_exp = regiao(regs, "ATM:veg_export", "Max (s)")
    carga, _ = regiao(regs, "VEG:load", "Max (s)")
    copia, _ = regiao(regs, "VEG:copy_fields", "Max (s)")
    if not n_imp or not n_exp:
        raise ErroDados(f"{bench}: perfil sem as regiões ATM:veg_*")
    comp = {c["comp"].upper(): c for c in d["componentes_c1"]}
    con = {c["comp"].upper(): c for c in d["conectores_c1"]}

    def transf(nome: str) -> Optional[float]:
        return con.get(nome, {}).get("transferencia_s")

    ida, volta = transf("MPAS-TO-VEG"), transf("VEG-TO-MPAS")
    cap = imp_min + exp_max
    return {
        "bench": str(bench), "dt_coupling": int(info["dt_coupling"]),
        "campos_ida": n_in, "campos_volta": n_out, "carga": int(info.get("veg_load", 0)),
        "trocas": n_exp,
        "import_por_troca_s": imp_min / n_imp, "export_por_troca_s": exp_max / n_exp,
        "import_max_s": imp_max, "cap_s": cap, "carga_s": carga, "copia_s": copia,
        "conector_ida_s": ida, "conector_volta_s": volta,
        "acoplador_s": cap + (ida or 0.0) + (volta or 0.0) + copia,
        "init_s": sum(c["init_s"] for c in (comp["VEG"], con["MPAS-TO-VEG"], con["VEG-TO-MPAS"])),
        "run_atm_s": comp["MPAS"]["run_s"], "run_veg_s": comp["VEG"]["run_s"],
        "bloco_atm_s": comp["MPAS"]["run_s"] + comp["VEG"]["run_s"] + (ida or 0.0) + (volta or 0.0),
        "run_ocn_s": comp["OCN"]["run_s"] if "OCN" in comp else None,
        "total_s": d["decomposicao"]["parede_c1_s"],
    }


def ajusta(pontos: List[Tuple[float, float]]) -> Optional[Dict[str, float]]:
    """T(n) = a + b n por mínimos quadrados; None com menos de dois n distintos."""
    if len({n for n, _t in pontos}) < 2:
        return None
    m = len(pontos)
    nm, tm = sum(n for n, _t in pontos) / m, sum(t for _n, t in pontos) / m
    b = sum((n - nm) * (t - tm) for n, t in pontos) / sum((n - nm) ** 2 for n, _t in pontos)
    a = tm - b * nm
    sq_tot = sum((t - tm) ** 2 for _n, t in pontos)
    sq_res = sum((t - a - b * n) ** 2 for n, t in pontos)
    return {"fixo_s": a, "por_campo_s": b, "r2": 1.0 - sq_res / sq_tot if sq_tot else 1.0,
            "n_max": max(n for n, _t in pontos), "pontos": m}


def fracao_fixa(aj: Dict[str, float]) -> float:
    """Parte fixa do custo com o maior número de campos do ajuste."""
    return aj["fixo_s"] / (aj["fixo_s"] + aj["por_campo_s"] * aj["n_max"])


def secao_ajuste(exps: List[Dict], dts: List[int]) -> Tuple[List[str], Dict]:
    linhas = ["## 2. O custo do cap cresce com o número de campos?\n",
              "| dt_coupling (s) | Sentido | Pontos | Parte fixa por troca (s) | "
              "Por campo e troca (s) | R² | Parte fixa com o maior n |",
              "| ---: | --- | ---: | ---: | ---: | ---: | ---: |"]
    ajustes: Dict[str, Dict] = {}
    for dt in dts:
        for sentido, campo_n, campo_t in (("importação", "campos_volta", "import_por_troca_s"),
                                          ("exportação", "campos_ida", "export_por_troca_s")):
            aj = ajusta([(e[campo_n], e[campo_t]) for e in exps if e["dt_coupling"] == dt])
            if aj is None:
                linhas.append(f"| {dt} | {sentido} | N/D | N/D | N/D | N/D | N/D |")
                continue
            ajustes[f"{sentido}_{dt}"] = aj
            linhas.append(f"| {dt} | {sentido} | {aj['pontos']} | {fmt(aj['fixo_s'], 6)} | "
                          f"{fmt(aj['por_campo_s'], 6)} | {fmt(aj['r2'], 4)} | "
                          f"{fmt(100 * fracao_fixa(aj), 1)} % |")
    linhas.append("\nParte fixa perto de zero e R² perto de 1: custo proporcional ao número de "
                  "campos. São precisos ao menos dois números de campos com o mesmo "
                  "dt_coupling; com só dois, o R² é sempre 1 e não testa a reta.\n")
    return linhas, ajustes


def relatorio(exps: List[Dict], ref: Dict[int, float]) -> Tuple[str, Dict]:
    L = ["# Custo da vegetação sintética no acoplador (C2)\n",
         f"Gerado por `extrai_custo_veg.py` v{VERSAO}. A vegetação é artificial: os campos "
         "passam pelo caminho real do cap e dos conectores, e a carga só gasta tempo.\n",
         "## 1. Custo de acrescentar o componente\n",
         "Tempos somados em toda a rodada, em segundos.\n",
         "| dt (s) | Ida | Volta | Carga (it.) | Trocas | Cap ATM | Conector ida | Conector volta | "
         "Cópia no VEG | Total no acoplador | Carga de cálculo |",
         "| ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |"]
    for e in exps:
        L.append(f"| {e['dt_coupling']} | {e['campos_ida']} | {e['campos_volta']} | {e['carga']} | "
                 f"{int(e['trocas'])} | {fmt(e['cap_s'])} | {fmt(e['conector_ida_s'], 4)} | "
                 f"{fmt(e['conector_volta_s'], 4)} | {fmt(e['copia_s'], 4)} | "
                 f"{fmt(e['acoplador_s'])} | {fmt(e['carga_s'])} |")
    L.append("\nCap ATM: importação no PET mais rápido (sem a espera pelo PET 0) mais exportação "
             "no PET mais lento.\n")
    sec, ajustes = secao_ajuste(exps, sorted({e["dt_coupling"] for e in exps}))
    L += sec
    L.append("## 3. Quem é o mais lento, e o que aparece no tempo total\n")
    L.append("| dt (s) | Ida | Volta | Carga (it.) | ATM + VEG (s) | OCN (s) | Mais lento | "
             "Inicialização do VEG (s) | Total C2 (s) | C2 − C1 (s) |")
    L.append("| ---: | ---: | ---: | ---: | ---: | ---: | --- | ---: | ---: | ---: |")
    for e in exps:
        e["mais_lento"] = (None if e["run_ocn_s"] is None else
                           "ATM + VEG" if e["bloco_atm_s"] > e["run_ocn_s"] else "OCN")
        r = ref.get(e["dt_coupling"])
        e["acrescimo_total_s"] = e["total_s"] - r if r is not None and e["total_s"] else None
        L.append(f"| {e['dt_coupling']} | {e['campos_ida']} | {e['campos_volta']} | {e['carga']} | "
                 f"{fmt(e['bloco_atm_s'])} | {fmt(e['run_ocn_s'])} | {e['mais_lento'] or 'N/D'} | "
                 f"{fmt(e['init_s'])} | "
                 f"{fmt(e['total_s'])} | {fmt(e['acrescimo_total_s'])} |")
    L.append("\nInicialização do VEG: fases de início do componente e dos dois conectores dele "
             "(pesos de interpolação), pagas uma vez por rodada.")
    L.append("\nCom o oceano mais lento, o custo da vegetação fica dentro da espera da atmosfera e "
             "quase não aparece em C2 − C1; com ATM + VEG mais lento, aparece inteiro. Uma "
             "diferença menor que a variação entre repetições de C1, na mesma divisão de PETs, não "
             "quer dizer nada."
             + ("" if ref else " Sem --ref, a coluna C2 − C1 fica vazia.") + "\n")
    return "\n".join(L), {"versao": VERSAO, "referencia_c1_s": ref, "experimentos": exps,
                          "ajustes": ajustes}


def main(argv: Optional[List[str]] = None) -> int:
    p = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    p.add_argument("bench", nargs="+", type=Path, help="diretórios de C2")
    p.add_argument("--ref", action="append", type=Path, default=[],
                   help="diretório de C1 sem vegetação (pode repetir)")
    p.add_argument("--saida", type=Path, default=Path("."))
    a = p.parse_args(argv)
    try:
        ref = le_referencia(a.ref)
        exps = sorted((le_experimento(b) for b in a.bench),
                      key=lambda e: (e["dt_coupling"], e["carga"], e["campos_ida"], e["campos_volta"]))
    except (ErroDados, OSError, KeyError) as e:
        print(f"ERRO: {e}", file=sys.stderr)
        return 1
    texto, dados = relatorio(exps, ref)
    a.saida.mkdir(parents=True, exist_ok=True)
    (a.saida / "custo_veg.md").write_text(texto, encoding="utf-8")
    (a.saida / "custo_veg.json").write_text(json.dumps(dados, indent=2, ensure_ascii=False),
                                            encoding="utf-8")
    print(texto)
    return 0


if __name__ == "__main__":
    sys.exit(main())
