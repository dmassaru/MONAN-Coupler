#!/usr/bin/env python3
"""extrai_escala.py: tempos do teste de escalabilidade do MONAN-A sozinho.

Lê os diretórios p<PETs>/rep<R> montados por prepara_escala.py e escreve
escala.md e escala.json: tempo por parcela, aceleração, eficiência, comparação
com a hipótese usada na estimativa da janela de 2 horas (custo-base/README.md,
seção 10.4) e a estimativa refeita com a atmosfera medida.

Uso: module load cray-python; python3 extrai_escala.py DIR

INPE / CGCT / DIMNT, GT Acoplamento de Modelos
"""
import json
import re
import sys
from pathlib import Path
from statistics import mean
from typing import Dict, List, Optional

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "custo-base"))
from extrai_custo_base import (le_parede, le_passos_mpas,  # noqa: E402
                               le_timers_mpas, trabalho_mpas)

PPN = 128
# Parâmetros da estimativa (custo-base/README.md, seção 10.4), em s por dia
# simulado, com m = PETs da atmosfera / 128.
ATM_HIPOTESE = 572.0     # integração, diagnóstico e saída, dividido por m
CAP_POR_M = 7.5          # cap da atmosfera, troca a cada 3600 s
OCEANO = 663.0           # dividido por m
MEDIADOR = 11.0
JANELA_UTIL = 7200.0 - 300.0
MARGEM = 0.30
# C0 de 120 km com 128 PETs (26/12/2026): 320 células por PET, 144 passos.
INTEGRACAO_120KM = 68.0 / 144


def le_info(raiz: Path) -> Dict[str, str]:
    arq = raiz / "escala.info"
    if not arq.is_file():
        sys.exit(f"ERRO: {arq} não encontrado")
    return dict(ln.split("=", 1) for ln in arq.read_text().splitlines()
                if "=" in ln and not ln.startswith("#"))


def le_rodada(d: Path, passos_esperados: int) -> Optional[Dict[str, float]]:
    """Tempos de uma rodada; None (com aviso) se ela não serve."""
    log = d / "log.atmosphere.0000.out"
    if not log.is_file():
        return None
    texto = log.read_text(errors="replace")
    timers, passos = le_timers_mpas(log), le_passos_mpas(log)
    trabalho = trabalho_mpas(passos)
    motivo = ""
    if "total time" not in timers or trabalho is None:
        motivo = "não chegou ao fim (sem tabela de timers)"
    elif passos["passos"] != passos_esperados:
        motivo = f"{int(passos['passos'])} passos, esperados {passos_esperados}"
    elif re.search(r"global min, max.*\bNaN\b", texto, re.I):
        motivo = "NaN no vento"
    if motivo:
        print(f"AVISO: {d.parent.name}/{d.name} descartada: {motivo}", file=sys.stderr)
        return None
    total = timers["total time"][0]
    return {"integracao_s": passos["integracao_s"], "trabalho_s": trabalho,
            "diag_saida_s": trabalho - passos["integracao_s"],
            "total_s": total, "fora_do_laco_s": total - trabalho,
            "mpiexec_s": le_parede(d / "logs" / "c0_run.log", r"parede_mpiexec_s=([\d.]+)") or 0.0}


def coleta(raiz: Path, info: Dict[str, str]) -> List[Dict]:
    pontos = []
    for d in sorted(raiz.glob("p[0-9]*")):
        rodadas = [r for r in (le_rodada(x, int(info["passos"]))
                               for x in sorted(d.glob("rep*"))) if r]
        if not rodadas:
            print(f"AVISO: {d.name} sem rodada válida", file=sys.stderr)
            continue
        pets = int(d.name[1:])
        pt = {k: mean(r[k] for r in rodadas) for k in rodadas[0]}
        tr = [r["trabalho_s"] for r in rodadas]
        pt.update(pets=pets, nos=-(-pets // PPN), rodadas=len(rodadas),
                  amplitude_s=max(tr) - min(tr), celulas_por_pet=int(info["celulas"]) / pets)
        pontos.append(pt)
    return sorted(pontos, key=lambda q: q["pets"])


def deriva(pontos: List[Dict], passos: int) -> None:
    ref = pontos[0]
    for q in pontos:
        m = q["pets"] / PPN
        q["aceleracao"] = ref["trabalho_s"] / q["trabalho_s"]
        q["eficiencia"] = q["aceleracao"] * ref["pets"] / q["pets"]
        q["hipotese_s"] = ATM_HIPOTESE / m
        q["medido_sobre_hipotese"] = q["trabalho_s"] / q["hipotese_s"]
        q["integracao_por_passo_s"] = q["integracao_s"] / passos
        q["recursos_pet_s"] = q["trabalho_s"] * q["pets"]
        atm = q["trabalho_s"] + CAP_POR_M * m
        q["acoplado_s_dia"] = max(atm, OCEANO / m) + MEDIADOR
        q["limita"] = "atmosfera" if atm >= OCEANO / m else "oceano"
        q["dias_2h"] = JANELA_UTIL / q["acoplado_s_dia"]


def br(x: float, nd: int = 1) -> str:
    return f"{x:,.{nd}f}".replace(",", " ").replace(".", ",")


def tabela(cab: List[str], linhas: List[List[str]]) -> List[str]:
    return ["| " + " | ".join(cab) + " |", "|" + " ---: |" * len(cab)] + \
           ["| " + " | ".join(x) + " |" for x in linhas] + [""]


def relatorio(info: Dict[str, str], pontos: List[Dict]) -> str:
    ref = pontos[0]
    L = [f"# Escalabilidade do MONAN-A sozinho, malha {info['malha']}", "",
         f"{int(info['celulas'])} células, passo de {info['config_dt']} s, 1 dia simulado "
         f"({info['passos']} passos). Tempos em segundos, média das rodadas.", "",
         "## Tempo medido", ""]
    L += tabela(["PETs", "Nós", "Células por PET", "Rodadas", "Integração", "Diagnóstico e saída",
                 "Laço de tempo", "Amplitude", "Fora do laço", "Total"],
                [[str(q["pets"]), str(q["nos"]), br(q["celulas_por_pet"], 0), str(q["rodadas"]),
                  br(q["integracao_s"]), br(q["diag_saida_s"]), br(q["trabalho_s"]),
                  br(q["amplitude_s"]) if q["rodadas"] > 1 else "-",
                  br(q["fora_do_laco_s"]), br(q["total_s"])] for q in pontos])
    L += ["Laço de tempo = integração + diagnóstico + saída. Fora do laço: quase só a "
          "inicialização, paga uma vez por rodada.", "",
          f"## Escalabilidade, em relação a {ref['pets']} PETs", ""]
    L += tabela(["PETs", "Aceleração", "Eficiência", "Hipótese (s)", "Medido ÷ hipótese", "Recursos (PET·s)"],
                [[str(q["pets"]), br(q["aceleracao"], 2), br(100 * q["eficiencia"], 0) + " %",
                  br(q["hipotese_s"]), br(q["medido_sobre_hipotese"], 2),
                  br(q["recursos_pet_s"], 0)] for q in pontos])
    L += [f"Hipótese: {ATM_HIPOTESE:.0f} s ÷ (PETs ÷ {PPN}), escalabilidade ideal a partir de 120 km. "
          f"Até {br(1 / (1 - MARGEM), 2)}, a margem de {100 * MARGEM:.0f} % da estimativa cobre a diferença.", ""]
    for q in pontos:
        if q["pets"] == 512:
            L += [f"Mesma carga por PET (320 células): {br(q['integracao_por_passo_s'], 3)} s por passo aqui, "
                  f"com 512 PETs, e {br(INTEGRACAO_120KM, 3)} s a 120 km, com 128 PETs.", ""]
    L += ["## Janela de 2 horas, refeita com a atmosfera medida", ""]
    L += tabela(["PETs da atmosfera", "Tempo por dia no acoplado (s)", "Quem limita", "Dias em 2 h",
                 f"Com {100 * MARGEM:.0f} % de margem"],
                [[str(q["pets"]), br(q["acoplado_s_dia"], 0), q["limita"], br(q["dias_2h"], 0),
                  br((1 - MARGEM) * q["dias_2h"], 0)] for q in pontos])
    L += ["Só a atmosfera foi medida. O oceano (663 s ÷ m), o cap (7,5 s × m) e o mediador (11 s) "
          "continuam estimados, com m = PETs da atmosfera ÷ 128.", ""]
    return "\n".join(L)


def main() -> None:
    if len(sys.argv) != 2 or sys.argv[1] in ("-h", "--help"):
        sys.exit(__doc__)
    raiz = Path(sys.argv[1]).resolve()
    info = le_info(raiz)
    pontos = coleta(raiz, info)
    if not pontos:
        sys.exit("ERRO: nenhuma rodada válida")
    deriva(pontos, int(info["passos"]))
    texto = relatorio(info, pontos)
    (raiz / "escala.md").write_text(texto)
    (raiz / "escala.json").write_text(json.dumps({"info": info, "pontos": pontos}, indent=2, ensure_ascii=False))
    print(texto)


if __name__ == "__main__":
    main()
