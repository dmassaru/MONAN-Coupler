#!/usr/bin/env python3
"""extrai_acoplado.py: custo do cap da atmosfera em função do número de PETs.

Lê os diretórios p<PETs>/rep<R> montados por prepara_acoplado.py, chama o
custo-base/extrai_custo_base.py em cada rodada e escreve acoplado.md e
acoplado.json: o cap separado em importação e exportação, a comparação com a
hipótese da estimativa (7,5 s x PETs / 128 por dia simulado), os demais tempos
do acoplado e a janela de 2 horas refeita com o cap medido.

Uso: module load cray-python
     python3 extrai_acoplado.py DIR [DIR2 ...] [--c0 DIR_DO_PREPARA_ESCALA]

Com mais de um DIR, um ponto repetido vale o do último: serve para refazer um
número de PETs em outro destino. O relatório é gravado no primeiro DIR e mostra
o cap das rodadas substituídas.

INPE / CGCT / DIMNT, GT Acoplamento de Modelos
"""
import argparse
import json
import subprocess
import sys
from pathlib import Path
from statistics import mean
from typing import Dict, List, Optional, Tuple

from extrai_escala import (CAP_POR_M, JANELA_UTIL, MARGEM, MEDIADOR, OCEANO,
                           PPN, br, tabela)

EXTRATOR = Path(__file__).resolve().parents[1] / "custo-base" / "extrai_custo_base.py"


def le_info(raiz: Path) -> Dict[str, str]:
    arq = raiz / "acoplado.info"
    if not arq.is_file():
        sys.exit(f"ERRO: {arq} não encontrado")
    return dict(ln.split("=", 1) for ln in arq.read_text().splitlines()
                if "=" in ln and not ln.startswith("#"))


def le_rodada(d: Path, c0: Optional[Path], passos: int) -> Optional[Dict[str, float]]:
    """Tempos de uma rodada; None se ela não rodou ou não serve."""
    if not (d / "C1" / "ESMF_Profile.summary").is_file():
        if any((d / "C1" / "logs").glob("PET*.esmApp.log")):
            print(f"AVISO: {d.parent.name}/{d.name} descartada: rodou, mas não tem "
                  "ESMF_Profile.summary", file=sys.stderr)
        return None
    cmd = [sys.executable, str(EXTRATOR), "--bench", str(d), "--sem-balanceamento"]
    if c0:
        cmd += ["--c0", str(c0)]
    r = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, universal_newlines=True)
    motivo = ""
    dados = {}
    if r.returncode != 0:
        motivo = r.stderr.strip()
    else:
        dados = json.loads((d / "custo_base.json").read_text())
        dec = dados["decomposicao"]
        if not dec["trabalho_mpas_c1_s"]:
            motivo = "sem as linhas de tempo por passo no log do MPAS"
        elif dec["passos_mpas_c1"] != passos:
            motivo = f"{dec['passos_mpas_c1']:.0f} passos da atmosfera, esperados {passos}"
        elif dec["run_mpas_c1_pet0_s"] is None:
            motivo = "sem a tabela do PET 0 (o perfil precisa da saída TEXT)"
    if motivo:
        print(f"AVISO: {d.parent.name}/{d.name} descartada: {motivo}", file=sys.stderr)
        return None
    comp = {c["comp"].upper(): c for c in dados["componentes_c1"]}
    etapas = {e["regiao"]: e["tempo_s"] for e in dados["etapas_cap_atm_c1"]}
    out = {"cap_s": dec["custo_cap_atm_s"], "importacao_s": etapas.get("ATM:import"),
           "exportacao_s": etapas.get("ATM:export"), "trabalho_s": dec["trabalho_mpas_c1_s"],
           "run_atm_s": dec["run_mpas_c1_s"], "transferencia_s": dec["custo_conectores_s"],
           "total_s": dec["parede_c1_s"], "c0_total_s": dec["parede_c0_s"] if c0 else None,
           "c0_trabalho_s": dec["trabalho_mpas_c0_s"] if c0 else None,
           "trocas": dados["passos_acoplamento"],
           "rede": dados["benchmark_info"].get("rede_modo", "padrão")}
    for nome in ("OCN", "ICE", "MED"):
        out[f"run_{nome.lower()}_s"] = comp[nome]["run_s"] if nome in comp else None
    out["init_s"] = comp["ESM"]["init_s"] if "ESM" in comp else None
    return out


def media(valores: List[Optional[float]]) -> Optional[float]:
    v = [x for x in valores if x is not None]
    return mean(v) if v else None


def coleta(raiz: Path, c0: Optional[Path], info: Dict[str, str]) -> List[Dict]:
    pontos = []
    for d in sorted(raiz.glob("p[0-9]*")):
        rodadas = []
        for x in sorted(d.glob("rep*")):
            par = c0 / d.name / x.name if c0 else None
            if par and not (par / "log.atmosphere.0000.out").is_file():
                print(f"AVISO: {par} não rodou; {d.name}/{x.name} fica sem C0", file=sys.stderr)
                par = None
            r = le_rodada(x, par, int(info["passos"]))
            if r:
                rodadas.append(r)
        if not rodadas:
            print(f"AVISO: {d.name} sem rodada válida", file=sys.stderr)
            continue
        pt: Dict = {k: media([r[k] for r in rodadas]) for k in rodadas[0] if k != "rede"}
        pt["rede"] = " e ".join(sorted({r["rede"] for r in rodadas}))
        caps = [r["cap_s"] for r in rodadas]
        pt.update(pets=int(d.name[1:]), rodadas=len(rodadas), cap_amplitude_s=max(caps) - min(caps))
        pontos.append(pt)
    return sorted(pontos, key=lambda q: q["pets"])


def junta(grupos: List[List[Dict]]) -> List[Dict]:
    """Um ponto por número de PETs: o do último grupo que o tem."""
    final: Dict[int, Dict] = {}
    for grupo in grupos:
        for q in grupo:
            velho = final.get(q["pets"])
            q["substituidos"] = (velho["substituidos"] + [
                {k: velho[k] for k in ("rodadas", "rede", "cap_s", "total_s")}]) if velho else []
            final[q["pets"]] = q
    return [final[p] for p in sorted(final)]


def deriva(pontos: List[Dict]) -> None:
    for q in pontos:
        m = q["pets"] / PPN
        q["cap_por_troca_s"] = q["cap_s"] / q["trocas"]
        q["cap_hipotese_s"] = CAP_POR_M * m
        q["cap_medido_sobre_hipotese"] = q["cap_s"] / q["cap_hipotese_s"]
        q["cap_fracao_run"] = q["cap_s"] / (q["cap_s"] + q["trabalho_s"])
        tempos = {"atmosfera": q["run_atm_s"], "oceano": q["run_ocn_s"] or 0.0, "gelo": q["run_ice_s"] or 0.0}
        q["limita_medido"] = max(tempos, key=lambda c: tempos[c])
        q["sobrecusto_s"] = q["total_s"] - q["c0_total_s"] if q["c0_total_s"] else None
        # Configuração final: oceano e mediador continuam estimados.
        atm = q["trabalho_s"] + q["cap_s"]
        q["final_s_dia"] = max(atm, OCEANO / m) + MEDIADOR
        q["final_limita"] = "atmosfera" if atm >= OCEANO / m else "oceano"
        q["dias_2h"] = JANELA_UTIL / q["final_s_dia"]


def ajuste(pontos: List[Dict]) -> Optional[Tuple[float, float]]:
    """Reta cap = a + b m, por mínimos quadrados; exige 3 pontos."""
    if len(pontos) < 3:
        return None
    x = [q["pets"] / PPN for q in pontos]
    y = [q["cap_s"] for q in pontos]
    xm, ym = mean(x), mean(y)
    b = sum((u - xm) * (v - ym) for u, v in zip(x, y)) / sum((u - xm) ** 2 for u in x)
    return ym - b * xm, b


def nd(x: Optional[float], casas: int = 1) -> str:
    return br(x, casas) if x is not None else "N/D"


def relatorio(info: Dict[str, str], pontos: List[Dict], reta: Optional[Tuple[float, float]]) -> str:
    L = [f"# Sistema acoplado com a atmosfera em {info['malha']}: custo do cap", "",
         f"{int(info['celulas'])} células, passo de {info['config_dt']} s, 1 dia simulado, "
         f"{pontos[0]['trocas']} trocas. Oceano em {info['ocn']} PETs e gelo em {info['ice']}, na grade "
         "atual. Tempos em segundos, média das rodadas.", "", "## Cap da atmosfera", ""]
    L += tabela(["PETs da atmosfera", "Rodadas", "Cap", "Amplitude", "Importação", "Exportação", "Por troca",
                 "Hipótese", "Medido ÷ hipótese", "Fração do Run da atmosfera"],
                [[str(q["pets"]), str(q["rodadas"]), br(q["cap_s"]),
                  br(q["cap_amplitude_s"]) if q["rodadas"] > 1 else "-",
                  nd(q["importacao_s"]), nd(q["exportacao_s"]), br(q["cap_por_troca_s"], 3),
                  br(q["cap_hipotese_s"]), br(q["cap_medido_sobre_hipotese"], 2),
                  br(100 * q["cap_fracao_run"], 0) + " %"] for q in pontos])
    L += ["Cap = Run da atmosfera no PET 0 - integração, diagnóstico e saída do MPAS na mesma rodada. "
          "Importação e exportação são os máximos entre os PETs das regiões `ATM:import` e `ATM:export`; "
          "a soma pode não fechar com o cap, porque inclui a espera entre PETs e deixa de fora a gravação "
          f"do diagnóstico. Hipótese: {br(CAP_POR_M)} s × PETs ÷ {PPN}.", ""]
    for q in pontos:
        if q["rede"] != "padrão":
            L += [f"{q['pets']} PETs: rede no modo `{q['rede']}` (`FI_CXI_RX_MATCH_MODE`).", ""]
        for v in q["substituidos"]:
            L += [f"{q['pets']} PETs: as rodadas acima substituem {v['rodadas']} anterior(es), no modo "
                  f"{v['rede']}, com cap de {br(v['cap_s'])} s e total de {br(v['total_s'])} s; agora, "
                  f"{br(q['cap_s'])} s e {br(q['total_s'])} s.", ""]
    if reta:
        sinal = "+" if reta[1] >= 0 else "-"
        L += [f"Reta ajustada aos pontos: cap = {br(reta[0])} {sinal} {br(abs(reta[1]), 2)} × (PETs ÷ {PPN}). "
              "O primeiro termo não depende dos PETs; o segundo cresce com eles.", ""]
    L += ["## Tempo do sistema acoplado", ""]
    L += tabela(["PETs da atmosfera", "Trabalho do MPAS", "Run da atmosfera", "Run do oceano", "Run do gelo",
                 "Mediador", "Transferência", "Inicialização", "Total", "C0", "C1 - C0", "Mais lento"],
                [[str(q["pets"]), br(q["trabalho_s"]), br(q["run_atm_s"]), nd(q["run_ocn_s"]), nd(q["run_ice_s"]),
                  nd(q["run_med_s"]), nd(q["transferencia_s"], 2), nd(q["init_s"]), br(q["total_s"]),
                  nd(q["c0_total_s"]), nd(q["sobrecusto_s"]), q["limita_medido"]] for q in pontos])
    lentos = [str(q["pets"]) for q in pontos if q["limita_medido"] != "atmosfera"]
    if lentos:
        L += [f"Com {', '.join(lentos)} PETs, a atmosfera não é o componente mais lento: o total e C1 - C0 "
              "incluem a espera por outro componente. O custo do cap, na primeira tabela, não inclui.", ""]
    L += ["## Janela de 2 horas, refeita com o cap medido", ""]
    L += tabela(["PETs da atmosfera", "Tempo por dia (s)", "Quem limita", "Dias em 2 h",
                 f"Com {100 * MARGEM:.0f} % de margem"],
                [[str(q["pets"]), br(q["final_s_dia"], 0), q["final_limita"], br(q["dias_2h"], 0),
                  br((1 - MARGEM) * q["dias_2h"], 0)] for q in pontos])
    L += [f"Atmosfera e cap medidos. O oceano na resolução final ({OCEANO:.0f} s ÷ m) e o mediador "
          f"({MEDIADOR:.0f} s) continuam estimados, com m = PETs da atmosfera ÷ {PPN}.", ""]
    return "\n".join(L)


def main() -> None:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("dir", type=Path, nargs="+")
    p.add_argument("--c0", type=Path, help="rodadas do C0 na mesma malha (prepara_escala.py)")
    a = p.parse_args()
    raizes = [d.resolve() for d in a.dir]
    raiz = raizes[0]
    infos = [le_info(d) for d in raizes]
    info = infos[0]
    for d, outro in zip(raizes, infos):
        difere = [k for k in ("malha", "passos", "ocn", "ice") if outro.get(k) != info.get(k)]
        if difere:
            sys.exit(f"ERRO: {d} difere de {raiz} em: {', '.join(difere)}")
    c0 = a.c0.resolve() if a.c0 else None
    pontos = junta([coleta(d, c0, info) for d in raizes])
    if not pontos:
        sys.exit("ERRO: nenhuma rodada válida")
    deriva(pontos)
    reta = ajuste(pontos)
    texto = relatorio(info, pontos, reta)
    (raiz / "acoplado.md").write_text(texto)
    (raiz / "acoplado.json").write_text(json.dumps(
        {"info": info, "pontos": pontos, "cap_reta": reta}, indent=2, ensure_ascii=False))
    print(texto)


if __name__ == "__main__":
    main()
