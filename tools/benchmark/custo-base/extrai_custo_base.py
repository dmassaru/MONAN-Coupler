#!/usr/bin/env python3
"""extrai_custo_base.py: custo base do acoplamento a partir de C0 e C1.

INPE / CGCT / DIMNT, GT Acoplamento de Modelos.
MONAN-A 2.0 (MPAS 8.3.1) x MOM6 + SIS2, NUOPC/ESMF 8.9.1.

Lê os resultados dos dois experimentos montados por prepara-experimentos.sh:

  C0  MONAN-A sozinho: tabela de timers do MPAS (log.atmosphere.0000.out) e
      o tempo de execução do mpiexec (logs/c0_run.log).
  C1  acoplado, com ESMF_RUNTIME_PROFILE=ON: ESMF_Profile.summary (tempo de
      cada fase de componente e de conector, resumido sobre os PETs), os
      logs por PET (lidos pelo analisa_balanceamento_pets.py), o relatório
      dos conectores no log do PET 0 (lista de campos de cada conector) e a
      tabela de timers do MPAS (log.atmosphere.0000*.out).

e escreve no diretório do benchmark:

  custo_base.md     relatório legível
  custo_base.json   números, para comparar com C2 (vegetação) depois
  custo_base_regioes.csv  todas as regiões do perfil do ESMF

Decomposição do custo (ver README.md, seção 4):

  sobrecusto do acoplamento  = [ESMF](C1) - total time(C0)
                               (os dois sem o lançamento do mpiexec)
  trabalho do MPAS           = integração + diagnóstico + saída, somas das
                               linhas impressas a cada passo no log do MPAS
  custo do cap da atmosfera  = Run(MPAS em C1) - trabalho do MPAS(C1)
  custo do mediador          = Run(MED)          (perfil do ESMF)
  custo de cada conector     = transferência, medida nos PETs da origem
                               (a espera embutida no conector sai à parte)
  custo por troca            = custo / chamadas
  custo por campo (estimado) = custo do conector / campos do conector
  custo computacional        = Run x PETs do componente (PET.s)

O componente mais lento em tempo de execução (o que faz os outros esperarem)
não é necessariamente o de maior custo computacional, em PET.s: com 128 + 20 + 4, a atmosfera
custa cerca de cinco vezes o oceano em PET.s, mas o oceano, com 20 PETs,
termina o passo depois dela (docs/uso-analisa-balanceamento.md, seção 9.1).

Uso:
  python3 extrai_custo_base.py --bench DIR_BENCH
  python3 extrai_custo_base.py --c0 DIR_C0 --c1 DIR_C1 --steps 24

Os experimentos C2 (vegetação sintética, prepara-experimentos.sh --veg) têm o
mesmo formato de C1 e passam por este extrator; extrai_custo_veg.py os compara.

Requer Python 3.7 ou mais novo (ver docs/uso-analisa-balanceamento.md, seção 3).
"""
from __future__ import annotations

import argparse
import csv
import json
import re
import subprocess
import sys
from dataclasses import dataclass, field
from pathlib import Path
from typing import Dict, Iterable, List, Optional, Tuple

VERSAO = "0.6"

# ---------------------------------------------------------------------------
# Perfil do ESMF
# ---------------------------------------------------------------------------
# SUPOSIÇÃO S5: o ESMF_Profile.summary do ESMF 8.9.1 é uma tabela de largura
# fixa com um cabeçalho que começa por "Region" e colunas numéricas à
# direita; a profundidade da região é dada pela indentação do nome. O
# leitor abaixo não fixa as colunas: toma os nomes do cabeçalho e conta as
# colunas numéricas a partir da direita, de modo que serve também para as
# tabelas por PET, que têm outras colunas.
#
# Tabelas por PET (ESMF 8.9.1, ESMCI_Trace.C e ESMF_Init.F90): com a saída
# TEXT e log_kind = 'multi' (exigido pelo benchmark), o ESMF grava a tabela
# de cada PET no log do PET (logs/PETnnn.esmApp.log), depois da linha
# "**** Region Timings ****", e não em ESMF_Profile.NNN. Os arquivos
# ESMF_Profile.NNN só aparecem com log_kind 'none' ou 'multi_on_error'. Cada
# linha da tabela no log tem o prefixo do log do ESMF:
#   AAAAMMDD HHMMSS.mmm INFO  PETnnn [carimbo de alta resolução] <mensagem>
# e a mensagem guarda a indentação do nome da região.

_RE_NUM = re.compile(r"^-?\d+(\.\d+)?([eE][-+]?\d+)?$")
_RE_REGIAO = re.compile(r"^\[(?P<comp>[^\]]+)\]\s*(?P<fase>.*)$")


@dataclass
class Regiao:
    nome: str
    profundidade: int
    valores: Dict[str, float]
    pai: Optional[str] = None
    caminho: Tuple[str, ...] = ()

    @property
    def comp(self) -> Optional[str]:
        m = _RE_REGIAO.match(self.nome)
        return m.group("comp") if m else None

    @property
    def fase(self) -> str:
        m = _RE_REGIAO.match(self.nome)
        return m.group("fase").strip() if m else self.nome


_RE_COLUNA = re.compile(
    r"Region|PETs|PEs|Count|Total \(s\)|Self \(s\)|Mean \(s\)|Min \(s\)|"
    r"Max \(s\)|Min PET|Max PET|Mean|Min|Max|Total|Self")


def _colunas_cabecalho(linha: str) -> List[str]:
    return _RE_COLUNA.findall(linha)


def _le_tabela(linhas: Iterable[str], origem: str,
               para_no_fim: bool = False) -> Tuple[List[str], List[Regiao]]:
    """Lê uma tabela de perfil do ESMF (cabeçalho 'Region' e uma linha por
    região). Com para_no_fim, termina na primeira linha que não é região."""
    colunas: List[str] = []
    regioes: List[Regiao] = []
    pilha: List[Tuple[int, str]] = []
    indent_base: Optional[int] = None
    for linha in linhas:
        if not linha.strip():
            continue
        if not colunas:
            if linha.lstrip().startswith("Region"):
                colunas = _colunas_cabecalho(linha)
            continue
        toks = linha.split()
        n_num = len(colunas) - 1
        if len(toks) <= n_num or not all(_RE_NUM.match(t) for t in toks[-n_num:]):
            if para_no_fim:
                break
            continue
        nums = [float(t) for t in toks[-n_num:]]
        nome = " ".join(toks[:-n_num])
        indent = len(linha) - len(linha.lstrip())
        if indent_base is None:
            indent_base = indent
        prof = max(0, (indent - indent_base) // 2)
        while pilha and pilha[-1][0] >= prof:
            pilha.pop()
        pai = pilha[-1][1] if pilha else None
        caminho = tuple(n for _p, n in pilha)
        pilha.append((prof, nome))
        regioes.append(Regiao(nome, prof, dict(zip(colunas[1:], nums)), pai, caminho))
    if not colunas:
        raise ValueError(f"{origem}: cabeçalho 'Region' não encontrado")
    return colunas, regioes


def le_perfil_esmf(path: Path) -> Tuple[List[str], List[Regiao]]:
    """Lê um ESMF_Profile.summary (ou ESMF_Profile.NNN)."""
    return _le_tabela(path.read_text(errors="replace").splitlines(), str(path))


_RE_LINHA_LOG = re.compile(
    r"^\d{8} \d{6}\.\d{3} \S+\s+PET(?P<pet>\d+) (?:\s*\d+\.\d{6} )?(?P<msg>.*)$")


def le_perfil_log_pet(path: Path) -> Tuple[int, List[str], List[Regiao]]:
    """Lê a tabela 'Region Timings' de um log de PET (PETnnn.esmApp.log).

    Devolve o número do PET, as colunas e as regiões. ValueError se o log não
    tem a tabela (perfil desligado ou saída sem TEXT)."""
    pet: Optional[int] = None
    msgs: List[str] = []
    for linha in path.read_text(errors="replace").splitlines():
        m = _RE_LINHA_LOG.match(linha)
        if not m:
            continue
        if "Region Timings" in m.group("msg"):
            pet, msgs = int(m.group("pet")), []   # vale a última tabela
            continue
        if pet is not None:
            msgs.append(m.group("msg"))
    if pet is None:
        raise ValueError(f"{path}: sem a tabela 'Region Timings'")
    colunas, regioes = _le_tabela(msgs, str(path), para_no_fim=True)
    return pet, colunas, regioes


def _valor(r: Regiao, *chaves: str) -> Optional[float]:
    """Primeiro valor cuja coluna contém uma das chaves (sem maiúsculas)."""
    for k in chaves:
        for col, v in r.valores.items():
            if k.lower() in col.lower():
                return v
    return None


@dataclass
class CustoFase:
    comp: str
    fase: str
    chamadas: float
    media_s: Optional[float]
    max_s: Optional[float]
    min_s: Optional[float]
    min_pet: Optional[int] = None
    max_pet: Optional[int] = None
    na_inicializacao: bool = False

    @property
    def total_max_s(self) -> Optional[float]:
        """Tempo do PET mais lento. No summary, 'Max' é o total do PET mais
        lento na região (SUPOSIÇÃO S5); é o que limita o passo."""
        return self.max_s


def custos_por_componente(regioes: List[Regiao]) -> Dict[str, List[CustoFase]]:
    """Agrupa as fases de componente e de conector (regiões '[X] Fase')."""
    out: Dict[str, List[CustoFase]] = {}
    for r in regioes:
        comp = r.comp
        if comp is None or comp.upper() == "ESMF":
            continue
        cf = CustoFase(
            comp=comp,
            fase=r.fase,
            chamadas=_valor(r, "Count") or 0.0,
            media_s=_valor(r, "Mean", "Total"),
            max_s=_valor(r, "Max (s)", "Max"),
            min_s=_valor(r, "Min (s)", "Min"),
            min_pet=_pet(r, "Min PET"),
            max_pet=_pet(r, "Max PET"),
            na_inicializacao=_na_inicializacao(r),
        )
        out.setdefault(comp, []).append(cf)
    return out


def _pet(r: Regiao, coluna: str) -> Optional[int]:
    v = r.valores.get(coluna)
    return int(v) if v is not None else None


def _eh_fase_init(fase: str) -> bool:
    f = fase.lower()
    return f.startswith(("init", "ipdv"))


def _na_inicializacao(r: Regiao) -> bool:
    """A região está dentro de uma fase de inicialização ('[ESM] Init 1').

    O NUOPC executa os conectores uma vez durante a inicialização (troca dos
    dados iniciais); essa chamada aparece como '[X-TO-Y] RunPhase1' dentro de
    '[ESM] Init 1' e não é uma troca do ciclo de acoplamento."""
    for nome in r.caminho:
        m = _RE_REGIAO.match(nome)
        if m and _eh_fase_init(m.group("fase").strip()):
            return True
    return False


def _pet_txt(pet: Optional[int], grupo: Optional[str]) -> str:
    if pet is None:
        return "N/D"
    return f"{pet} ({grupo})" if grupo else str(pet)


def teto_por_campo(linhas_con: List[Dict]) -> Optional[float]:
    """Maior custo de transferência por campo e por troca entre os conectores
    com número de campos conhecido."""
    vals = [r["transferencia_s"] / (r["chamadas_run"] * r["n_campos"]) for r in linhas_con
            if r.get("transferencia_s") is not None and r.get("n_campos") and r["chamadas_run"]]
    return max(vals) if vals else None


def eh_conector(comp: str) -> bool:
    return "-TO-" in comp.upper()


def soma_run(fases: List[CustoFase]) -> Tuple[float, float]:
    """(tempo, chamadas) somando as fases Run de primeiro nível."""
    t = 0.0
    n = 0.0
    for f in fases_run(fases):
        t += f.total_max_s or f.media_s or 0.0
        n += f.chamadas
    return t, n


def fases_run(fases: List[CustoFase]) -> List[CustoFase]:
    """Fases Run do ciclo de acoplamento (sem as da inicialização)."""
    return [f for f in fases if not f.na_inicializacao
            and (f.fase.lower().startswith("runphase") or f.fase.lower() == "run")]


def soma_init(fases: List[CustoFase]) -> float:
    """Fases de inicialização do NUOPC ('Init N', 'IPDvXXpY')."""
    return sum((f.total_max_s or 0.0) for f in fases
               if _eh_fase_init(f.fase) or f.fase.lower().startswith("initialize"))


# ---------------------------------------------------------------------------
# Regiões do coupler_trace (src/shared/coupler_trace.F90)
# ---------------------------------------------------------------------------
# 'MED:<etapa>'                 etapas do MediatorAdvance
# 'regrid:<rota>:<orig>><dest>' cada interpolação de campo (regrid_manager)
# Só contam as que estão dentro de uma fase Run; as da inicialização
# (primeira SST, máscara de terra) ficam de fora do custo por troca.

def _dentro_de_run(r: Regiao) -> bool:
    return any("runphase" in n.lower() for n in r.caminho)


def regioes_trace(regioes: List[Regiao], prefixo: str) -> List[Dict]:
    """Soma, por nome, as regiões com o prefixo dentro de fases Run."""
    acum: Dict[str, Dict] = {}
    for r in regioes:
        if not r.nome.startswith(prefixo) or not _dentro_de_run(r):
            continue
        t = _valor(r, "Max (s)", "Max") or 0.0
        n = _valor(r, "Count") or 0.0
        e = acum.setdefault(r.nome, {"regiao": r.nome, "tempo_s": 0.0, "chamadas": 0.0,
                                     "dentro_de": set()})
        e["tempo_s"] += t
        e["chamadas"] += n
        mae = next((x for x in reversed(r.caminho) if x.startswith("MED:")), r.pai or "")
        e["dentro_de"].add(mae)
    out = []
    for e in acum.values():
        e["por_chamada_s"] = e["tempo_s"] / e["chamadas"] if e["chamadas"] else None
        e["dentro_de"] = ", ".join(sorted(e["dentro_de"]))
        if e["regiao"].startswith("regrid:"):
            partes = e["regiao"].split(":", 2)
            e["rota"] = partes[1] if len(partes) > 1 else "?"
            e["campos"] = partes[2] if len(partes) > 2 else "?"
        out.append(e)
    return sorted(out, key=lambda x: -x["tempo_s"])


# ---------------------------------------------------------------------------
# Transferência e espera nos conectores
# ---------------------------------------------------------------------------
# No modo concorrente, o mediador ocupa todos os PETs, e todo conector envolve
# todos eles. Um PET que termina o seu componente antes entra no conector
# seguinte e fica parado até a origem entregar os dados; o perfil do ESMF conta
# essa parada como tempo do conector. Medido na rodada 3 de 23/12/2026
# (128 + 20 + 4): MPAS-TO-MED levou 0,006 s no PET 0 (atmosfera) e 83,7 s no
# PET 148 (gelo, que esperou a atmosfera). O máximo entre PETs mede a espera,
# não a transferência.
#
# Com as tabelas por PET (saída TEXT), a transferência é o acréscimo que o
# conector põe no caminho crítico. Cada PET p entra no conector depois de um
# trabalho anterior pre(p) e fica nele t(p); o último a entrar não espera
# ninguém, e o conector termina quando o último PET sai:
#   transferência = máx_p [pre(p) + t(p)] - máx_p pre(p)
#   - X-TO-MED: p nos PETs de X, pre(p) = Run de X no PET; em C2, o trabalho
#     da atmosfera inclui a vegetação, que roda nos mesmos PETs logo depois
#     dela (VEG e os dois conectores entre as duas);
#   - MED-TO-X: p em todos os PETs, pre(p) = Run do MED mais os conectores
#     MED-TO-* anteriores na sequência (ORDEM_SAIDA_MED).
# Os tempos são somas das 24 trocas; o máximo da soma aproxima a soma dos
# máximos quando o mesmo PET chega por último em todas as trocas.
# Na rodada 3 de 23/12/2026: MPAS-TO-MED 0,056 s em 24 trocas (o máximo
# entre os PETs da atmosfera, 0,288 s, inclui o desequilíbrio entre eles);
# MED-TO-MPAS 0,004 s (o máximo, 0,055 s, inclui a espera pelo PET 0, que
# grava o diagnóstico write_import_fields).
#
# Só com o summary, sem tempo por PET, vale a regra antiga:
#   - MED-TO-X: o máximo (teto, inclui o atraso do PET mais lento do MED);
#   - o PET do máximo é da origem: o máximo;
#   - o PET do mínimo é da origem: o mínimo (piso);
#   - senão, N/D.
# Espera = máximo - transferência.

ORDEM_SAIDA_MED = ("MED-TO-MPAS", "MED-TO-ATM", "MED-TO-OCN", "MED-TO-ICE")


def grupos_de_pets(info: Dict[str, str]) -> Dict[str, range]:
    """PETs de cada componente de C1 no pet_layout 'split' (ATM, OCN, ICE)."""
    try:
        a, o, i = (int(info[k]) for k in ("atm_pet_count", "ocn_pet_count", "ice_pet_count"))
    except (KeyError, ValueError):
        return {}
    return {"MPAS": range(0, a), "ATM": range(0, a), "VEG": range(0, a), "OCN": range(a, a + o),
            "ICE": range(a + o, a + o + i), "MED": range(0, a + o + i)}


def grupo_do_pet(pet: Optional[int], grupos: Dict[str, range]) -> Optional[str]:
    for nome in ("MPAS", "OCN", "ICE"):
        if pet is not None and nome in grupos and pet in grupos[nome]:
            return nome
    return None


def _tempos_conectores(regs: List[Regiao]) -> Dict[str, float]:
    """Tempo de Run de cada componente e conector no PET, sem as chamadas da
    inicialização."""
    tempos: Dict[str, float] = {}
    for r in regs:
        if r.comp and r.comp.upper() != "ESMF" and not _na_inicializacao(r) \
           and r.fase.lower().startswith("runphase"):
            tempos[r.comp] = tempos.get(r.comp, 0.0) + (_valor(r, "Total") or 0.0)
    return tempos


def le_perfis_por_pet(c1: Path) -> Tuple[Dict[int, Dict[str, float]], str]:
    """Tempo de Run de cada componente e conector em cada PET, sem as chamadas
    da inicialização, e a fonte lida. Procura, nesta ordem, as tabelas
    'Region Timings' nos logs dos PETs (C1/logs/PET*.esmApp.log,
    C1/PET*.esmApp.log ou os recortes em C1/perfil_pet/) e os arquivos ESMF_Profile.NNN. Vazio se nenhum
    existe (saída ESMF_RUNTIME_PROFILE_OUTPUT sem TEXT)."""
    out: Dict[int, Dict[str, float]] = {}
    logs = (sorted(c1.glob("logs/PET*.esmApp.log")) or sorted(c1.glob("PET*.esmApp.log"))
            or sorted(c1.glob("perfil_pet/PET*.esmApp.log")))
    for f in logs:
        try:
            pet, _c, regs = le_perfil_log_pet(f)
        except ValueError:
            continue
        out[pet] = _tempos_conectores(regs)
    if out:
        return out, f"tabelas 'Region Timings' de {len(out)} log(s) de PET"
    for f in sorted(c1.glob("ESMF_Profile.[0-9]*")):
        try:
            pet = int(f.suffix.lstrip("."))
            _c, regs = le_perfil_esmf(f)
        except ValueError:
            continue
        out[pet] = _tempos_conectores(regs)
    if out:
        return out, f"{len(out)} arquivo(s) ESMF_Profile.NNN"
    return out, "nenhuma (só o ESMF_Profile.summary)"


def _caminho_critico(comp: str, pets: range,
                     por_pet: Dict[int, Dict[str, float]]) -> Optional[Tuple[float, int]]:
    """Acréscimo do conector no caminho crítico e o PET que chega por último
    (ver o comentário acima). None se falta algum tempo."""
    origem = comp.upper().split("-TO-")[0]
    if origem == "MED":
        i = ORDEM_SAIDA_MED.index(comp.upper()) if comp.upper() in ORDEM_SAIDA_MED else 0
        anteriores = ["MED"] + list(ORDEM_SAIDA_MED[:i])
    else:
        anteriores = [origem]
        # Vegetação de C2, na ordem de insert_vegetation (run_sequences.F90):
        # VEG -> MPAS, MPAS, MPAS -> VEG, VEG
        if origem in ("MPAS", "ATM"):
            anteriores.append("VEG-TO-MPAS")
            if comp.upper().endswith("-TO-MED"):
                anteriores += ["MPAS-TO-VEG", "VEG"]
    pre: Dict[int, float] = {}
    soma: Dict[int, float] = {}
    for p in pets:
        d = por_pet.get(p, {})
        if comp not in d or anteriores[0] not in d:
            return None
        pre[p] = sum(d.get(k, 0.0) for k in anteriores)
        soma[p] = pre[p] + d[comp]
    if not pre:
        return None
    ultimo = max(pre, key=pre.get)
    return max(soma.values()) - pre[ultimo], ultimo


def analisa_conector(comp: str, fases: List[CustoFase], grupos: Dict[str, range],
                     por_pet: Dict[int, Dict[str, float]]) -> Dict:
    """Separa transferência e espera no tempo de Run de um conector."""
    runs = fases_run(fases)
    t_max = sum(f.max_s or 0.0 for f in runs)
    t_min = sum(f.min_s or 0.0 for f in runs)
    n = sum(f.chamadas for f in runs)
    pet_min = runs[0].min_pet if runs else None
    pet_max = runs[0].max_pet if runs else None
    origem = comp.upper().split("-TO-")[0]
    pets_origem = grupos.get(origem)
    transf: Optional[float] = None
    max_origem: Optional[float] = None
    pet_ultimo: Optional[int] = None
    if por_pet and pets_origem:
        cc = _caminho_critico(comp, pets_origem, por_pet)
        if cc is not None:
            transf = cc[0]
            fonte = "por PET: acréscimo no caminho crítico"
            pet_ultimo = cc[1]
            max_origem = max(por_pet[p][comp] for p in pets_origem)
    if transf is None:
        if origem == "MED":
            transf, fonte = t_max, "máximo do summary: todos os PETs são origem (teto)"
        elif pets_origem and pet_max in pets_origem:
            transf, fonte = t_max, "máximo, num PET da origem: ninguém esperou a origem"
        elif pets_origem and pet_min in pets_origem:
            transf, fonte = t_min, "mínimo do summary, num PET da origem (piso)"
        else:
            fonte = "sem dado: o PET do mínimo não é da origem"
    return {"run_max_s": t_max, "pet_max": pet_max, "grupo_max": grupo_do_pet(pet_max, grupos),
            "run_min_s": t_min, "pet_min": pet_min, "grupo_min": grupo_do_pet(pet_min, grupos),
            "chamadas_run": n, "transferencia_s": transf, "max_origem_s": max_origem,
            "pet_ultimo_a_chegar": pet_ultimo,
            "espera_s": (t_max - transf) if transf is not None else None,
            "fonte_transferencia": fonte}


# ---------------------------------------------------------------------------
# Campos por conector (relatório dos conectores no log do PET 0)
# ---------------------------------------------------------------------------
# Linha gravada por cpl_check.F90 (check_connector):
#   "... conector MPAS -> MED: 12 campo(s)"  seguida de "  <campo>  <opções>"
_RE_CONECTOR = re.compile(r"conector (\S+) -> (\S+): (\d+) campo\(s\)")


def campos_por_conector(logdir: Path) -> Dict[str, List[str]]:
    pet0 = None
    for nome in ("PET000.esmApp.log", "PET00.esmApp.log", "PET0.esmApp.log"):
        if (logdir / nome).is_file():
            pet0 = logdir / nome
            break
    if pet0 is None:
        return {}
    out: Dict[str, List[str]] = {}
    atual: Optional[str] = None
    faltam = 0
    for linha in pet0.read_text(errors="replace").splitlines():
        m = _RE_CONECTOR.search(linha)
        if m:
            atual = f"{m.group(1)}-TO-{m.group(2)}"
            faltam = int(m.group(3))
            out[atual] = []
            continue
        if atual and faltam > 0:
            # a mensagem vem depois do prefixo do ESMF_LogWrite
            msg = linha.split(" INFO ", 1)[-1]
            msg = re.sub(r"^.*?\]\s*", "", msg) if "]" in msg[:40] else msg
            nome = msg.strip().split()[0] if msg.strip() else ""
            if nome:
                out[atual].append(nome)
            faltam -= 1
            if faltam == 0:
                atual = None
    return out


# ---------------------------------------------------------------------------
# C0: timers do MPAS e tempo de execução
# ---------------------------------------------------------------------------
# Tabela impressa pelo mpas_timer no fim de log.atmosphere.0000.out:
#   "  1 total time       123.45678     1   ...  "
_RE_TIMER = re.compile(r"^\s*(\d+)\s+(.+?)\s+([\d.]+(?:[eE][-+]?\d+)?)\s+(\d+)\s")


def le_timers_mpas(path: Path) -> Dict[str, Tuple[float, int]]:
    out: Dict[str, Tuple[float, int]] = {}
    if not path.is_file():
        return out
    for linha in path.read_text(errors="replace").splitlines():
        m = _RE_TIMER.match(linha)
        if m:
            nome = m.group(2).strip()
            if nome not in out:  # primeira ocorrência (nível mais externo)
                out[nome] = (float(m.group(3)), int(m.group(4)))
    return out


# Nome do log do MPAS do PET 0. O mpas_log escreve log.atmosphere.0000.out
# quando o domainID é 0 (C0, atmosphere_model autônomo) e acrescenta
# ".dNNNN" (formato i4.4) quando é maior que 0. No acoplado, o nome visto na
# V1 de 24/12/2026 foi "log.atmosphere.0000.d****.out", com asteriscos
# literais (estouro do i4.4): o domainID não é atribuído pelo cap, e o nome
# pode variar entre rodadas. Por isso o log é procurado por padrão de nome,
# com os nomes lidos do diretório (os asteriscos nunca são interpretados).
PREFIXO_LOG_MPAS = "log.atmosphere.0000"


def candidatos_log_mpas(d: Path) -> List[Path]:
    """Arquivos log.atmosphere.0000*.out de d: primeiro o nome sem sufixo de
    domínio, depois os demais por data de modificação (o mais novo antes)."""
    if not d.is_dir():
        return []
    achados = [f for f in d.iterdir()
               if f.is_file() and f.name.startswith(PREFIXO_LOG_MPAS) and f.name.endswith(".out")]
    exato = [f for f in achados if f.name == PREFIXO_LOG_MPAS + ".out"]
    outros = sorted((f for f in achados if f not in exato),
                    key=lambda f: f.stat().st_mtime, reverse=True)
    return exato + outros


# Linhas que o mpas_atm_core.F (MONAN-Model 01962f0) escreve a cada passo,
# também no acoplado, que termina sem a tabela de timers:
#   " Begin timestep 2026-03-29_00:10:00"
#   " Timing for integration step: 0.3967 s"   (mesmo intervalo do timer
#        "time integration": mpas_dmpar_get_time em volta de atm_do_timestep)
#   "Timing for diagnostic computation: ... s"  e
#   "Timing for stream output: ... s"           (só nos passos com saída)
_RE_PASSO_MPAS = {
    "integracao_s": re.compile(r"Timing for integration step:\s*([\d.eE+-]+)\s*s"),
    "diagnostico_s": re.compile(r"Timing for diagnostic computation:\s*([\d.eE+-]+)\s*s"),
    "saida_s": re.compile(r"Timing for stream output:\s*([\d.eE+-]+)\s*s"),
}


def le_passos_mpas(path: Path) -> Dict[str, float]:
    """Soma, no log do MPAS do PET 0, os tempos impressos a cada passo, e
    conta os passos. Vazio se o log não tem 'Begin timestep'."""
    out: Dict[str, float] = {"passos": 0, "integracao_s": 0.0,
                             "diagnostico_s": 0.0, "saida_s": 0.0}
    for linha in path.read_text(errors="replace").splitlines():
        if "Begin timestep" in linha:
            out["passos"] += 1
            continue
        for chave, rx in _RE_PASSO_MPAS.items():
            m = rx.search(linha)
            if m:
                out[chave] += float(m.group(1))
                break
    return out if out["passos"] else {}


def trabalho_mpas(passos: Dict[str, float]) -> Optional[float]:
    """Integração + diagnóstico + saída do MPAS (somas por passo)."""
    if not passos or not passos.get("integracao_s"):
        return None
    return passos["integracao_s"] + passos.get("diagnostico_s", 0.0) + passos.get("saida_s", 0.0)


def _soma(*v: Optional[float]) -> Optional[float]:
    return None if any(x is None for x in v) else sum(v)


def acha_log_mpas(d: Path) -> Tuple[Optional[Path], Dict[str, Tuple[float, int]],
                                     Dict[str, float], int]:
    """Log do MPAS: o primeiro candidato (ver candidatos_log_mpas) com a
    tabela de timers; senão, o primeiro com passos; senão, o primeiro.
    Devolve o log, os timers, a soma por passo e o número de candidatos."""
    cand = candidatos_log_mpas(d)
    lidos = [(f, le_timers_mpas(f), le_passos_mpas(f)) for f in cand]
    for crit in (lambda t, p: bool(t), lambda t, p: bool(p), lambda t, p: True):
        for f, t, pa in lidos:
            if crit(t, pa):
                return f, t, pa, len(cand)
    return None, {}, {}, 0


def situacao_timers(log: Optional[Path], timers: Dict, passos: Dict, n_cand: int) -> str:
    if log is None:
        return f"log do MPAS não encontrado ({PREFIXO_LOG_MPAS}*.out)"
    extra = f" (entre {n_cand} arquivos {PREFIXO_LOG_MPAS}*.out)" if n_cand > 1 else ""
    tab = "com a tabela de timers" if timers else "sem a tabela de timers"
    pas = (f"{int(passos['passos'])} passos" if passos else "sem linhas 'Begin timestep'")
    return f"`{log.name}`, {tab}, {pas}{extra}"


def le_parede(path: Path, padrao: str) -> Optional[float]:
    if not path.is_file():
        return None
    m = re.search(padrao, path.read_text(errors="replace"))
    return float(m.group(1)) if m else None


# ---------------------------------------------------------------------------
# C1: analisa_balanceamento_pets.py
# ---------------------------------------------------------------------------
def roda_balanceamento(c1: Path, script: Path, steps: Optional[int]) -> Dict:
    js = c1 / "balanceamento_c1.json"
    cmd = [sys.executable, str(script), "--logdir", str(c1 / "logs"),
           "--json-out", str(js)]
    if steps:
        cmd += ["--steps", str(steps)]
    proc = subprocess.run(cmd, cwd=str(c1), stdout=subprocess.PIPE,
                          stderr=subprocess.STDOUT, universal_newlines=True)
    (c1 / "balanceamento_c1.txt").write_text(proc.stdout)
    if proc.returncode != 0 or not js.is_file():
        print(f"AVISO: analisa_balanceamento_pets.py falhou (rc={proc.returncode});"
              f" ver {c1 / 'balanceamento_c1.txt'}", file=sys.stderr)
        return {}
    return json.loads(js.read_text())


# ---------------------------------------------------------------------------
# Relatório
# ---------------------------------------------------------------------------
def fmt(v: Optional[float], nd: int = 3) -> str:
    return "N/D" if v is None else f"{v:.{nd}f}"


def le_info(bench: Optional[Path]) -> Dict[str, str]:
    if bench is None or not (bench / "benchmark.info").is_file():
        return {}
    out = {}
    for linha in (bench / "benchmark.info").read_text().splitlines():
        if "=" in linha and not linha.startswith("#"):
            k, v = linha.split("=", 1)
            out[k.strip()] = v.strip()
    return out


# Chave do benchmark.info com os PETs de cada componente de C1. O mediador
# roda em todos os PETs.
PETS_CHAVE = {"MPAS": "atm_pet_count", "ATM": "atm_pet_count", "VEG": "atm_pet_count", "OCN": "ocn_pet_count",
              "ICE": "ice_pet_count", "MED": "npes_c1"}


def pets_por_componente(info: Dict[str, str]) -> Dict[str, int]:
    """PETs de cada componente de C1, lidos do benchmark.info."""
    pets = {}
    for comp, chave in PETS_CHAVE.items():
        try:
            pets[comp] = int(info[chave])
        except (KeyError, ValueError):
            pass
    return pets


def main(argv: Optional[List[str]] = None) -> int:
    p = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    p.add_argument("--bench", type=Path, help="diretório com C0/ e C1/")
    p.add_argument("--c0", type=Path)
    p.add_argument("--c1", type=Path)
    p.add_argument("--steps", type=int, default=None,
                   help="passos de acoplamento (padrão: benchmark.info)")
    p.add_argument("--perfil", type=Path, default=None,
                   help="ESMF_Profile.summary de C1 (padrão: C1/ESMF_Profile.summary)")
    p.add_argument("--saida", type=Path, default=None,
                   help="diretório das saídas (padrão: --bench ou C1)")
    p.add_argument("--sem-balanceamento", action="store_true",
                   help="não roda o analisa_balanceamento_pets.py")
    a = p.parse_args(argv)

    # Caminhos absolutos: o analisa_balanceamento_pets.py roda com cwd=C1,
    # e um caminho relativo (--bench .) apontaria para o lugar errado.
    for nome in ("bench", "c0", "c1", "perfil", "saida"):
        if getattr(a, nome, None) is not None:
            setattr(a, nome, getattr(a, nome).resolve())
    c0 = a.c0 or (a.bench / "C0" if a.bench else None)
    c1 = a.c1 or (a.bench / "C1" if a.bench else None)
    if c1 is None:
        p.error("informe --bench ou --c1")
    info = le_info(a.bench)
    steps = a.steps or (int(info["passos_acoplamento"]) if "passos_acoplamento" in info else None)
    saida = a.saida or a.bench or c1
    saida.mkdir(parents=True, exist_ok=True)

    # ---- C1: perfil do ESMF
    perfil = a.perfil or (c1 / "ESMF_Profile.summary")
    if not perfil.is_file():
        print(f"ERRO: {perfil} não encontrado (C1 rodou com ESMF_RUNTIME_PROFILE=ON?)",
              file=sys.stderr)
        return 1
    _cols, regioes = le_perfil_esmf(perfil)
    with open(saida / "custo_base_regioes.csv", "w", newline="") as fh:
        w = csv.writer(fh)
        w.writerow(["regiao", "profundidade", "pai"] + _cols[1:])
        for r in regioes:
            w.writerow([r.nome, r.profundidade, r.pai or ""] +
                       [r.valores.get(c, "") for c in _cols[1:]])
    por_comp = custos_por_componente(regioes)
    campos = campos_por_conector(c1 / "logs") or campos_por_conector(c1 / "perfil_pet")
    grupos = grupos_de_pets(info)
    por_pet, fonte_por_pet = le_perfis_por_pet(c1)

    pets_comp = pets_por_componente(info)
    linhas_comp = []
    linhas_con = []
    for comp, fases in sorted(por_comp.items()):
        t_run, n_run = soma_run(fases)
        t_init = soma_init(fases)
        reg = {"comp": comp, "run_s": t_run, "chamadas_run": n_run,
               "init_s": t_init,
               "por_troca_s": (t_run / n_run) if n_run else None,
               "por_passo_s": (t_run / steps) if steps else None}
        if eh_conector(comp):
            reg.update(analisa_conector(comp, fases, grupos, por_pet))
            lista = campos.get(comp.upper(), campos.get(comp, []))
            reg["n_campos"] = len(lista) if lista else None
            reg["campos"] = lista
            t, n = reg["transferencia_s"], reg["chamadas_run"]
            reg["por_troca_s"] = (t / n) if (t is not None and n) else None
            reg["por_campo_por_troca_s"] = (
                reg["por_troca_s"] / len(lista)) if (lista and reg["por_troca_s"] is not None) else None
            linhas_con.append(reg)
        else:
            reg["pets"] = pets_comp.get(comp.upper())
            reg["pet_s"] = (t_run * reg["pets"]) if reg["pets"] else None
            linhas_comp.append(reg)

    etapas_med = regioes_trace(regioes, "MED:")
    interp = regioes_trace(regioes, "regrid:")
    etapas_atm = regioes_trace(regioes, "ATM:")

    # ---- C1: balanceamento (logs ESMF)
    bal: Dict = {}
    if not a.sem_balanceamento:
        script = Path(__file__).resolve().parents[2] / "coupler" / "analisa_balanceamento_pets.py"
        if script.is_file():
            bal = roda_balanceamento(c1, script, steps)

    log_c1, timers_c1, passos_c1, n_c1 = acha_log_mpas(c1)
    sit_timers_c1 = situacao_timers(log_c1, timers_c1, passos_c1, n_c1)

    # ---- C0
    log_c0, timers_c0, passos_c0, n_c0 = acha_log_mpas(c0) if c0 else (None, {}, {}, 0)
    sit_timers_c0 = situacao_timers(log_c0, timers_c0, passos_c0, n_c0) if c0 else "sem C0"
    parede_c0 = le_parede(c0 / "logs" / "c0_run.log", r"parede_mpiexec_s=([\d.]+)") if c0 else None
    # Integração no tempo: a soma das linhas por passo, que existe nos dois
    # experimentos (o acoplado não imprime a tabela de timers); na falta
    # dela, o timer "time integration" da tabela.
    integ_c0 = (passos_c0.get("integracao_s")
                or timers_c0.get("time integration", (None, 0))[0])
    integ_c1 = (passos_c1.get("integracao_s")
                or timers_c1.get("time integration", (None, 0))[0])
    total_c0 = timers_c0.get("total time", (None, 0))[0]
    trab_c0 = trabalho_mpas(passos_c0)
    trab_c1 = trabalho_mpas(passos_c1)

    # ---- C1: tempos de referência
    comp_atm = next((r for r in linhas_comp if r["comp"].upper() in ("MPAS", "ATM")), None)
    comp_med = next((r for r in linhas_comp if r["comp"].upper() == "MED"), None)
    # Região mais externa ([ESMF]): tempo de execução do esmApp entre
    # ESMF_Initialize e ESMF_Finalize, no PET mais lento.
    drv = next((r for r in regioes if r.profundidade == 0), None)
    run_atm_c1 = comp_atm["run_s"] if comp_atm else bal.get("atm_total_s")
    # Conectores: só a transferência; a espera é desbalanceamento entre
    # componentes e vai para uma linha própria.
    t_conectores = sum(r["transferencia_s"] if r["transferencia_s"] is not None else r["run_s"]
                       for r in linhas_con)
    t_espera_con = sum(r["espera_s"] or 0.0 for r in linhas_con)
    teto = teto_por_campo(linhas_con)

    decomp = {
        # C0 e C1 sem o lançamento do mpiexec: "total time" do MPAS em C0
        # e a região [ESMF] em C1. O mpiexec de C0 fica só como referência.
        "parede_c0_s": total_c0 or parede_c0,
        "origem_parede_c0": ("timer total time do MPAS" if total_c0
                             else "mpiexec (inclui o lançamento; não equivale a [ESMF])"),
        "mpiexec_c0_s": parede_c0,
        "parede_c1_s": _valor(drv, "Max", "Total") if drv else None,
        "sobrecusto_acoplamento_s": None,
        "integracao_mpas_c0_s": integ_c0,
        "integracao_mpas_c1_s": integ_c1,
        "passos_mpas_c0": passos_c0.get("passos"),
        "passos_mpas_c1": passos_c1.get("passos"),
        "run_mpas_c1_s": run_atm_c1,
        "diagnostico_mpas_c0_s": passos_c0.get("diagnostico_s"),
        "diagnostico_mpas_c1_s": passos_c1.get("diagnostico_s"),
        "saida_mpas_c0_s": passos_c0.get("saida_s"),
        "saida_mpas_c1_s": passos_c1.get("saida_s"),
        "trabalho_mpas_c0_s": trab_c0,
        "trabalho_mpas_c1_s": trab_c1,
        # O Run do MPAS em C1 contém integração, diagnóstico e saída do
        # próprio MPAS; o cap é o resto. Desconta o trabalho medido na mesma
        # rodada; sem as linhas por passo em C1, usa o de C0 e, por último,
        # só a integração de C0 (fórmula da v0.4, que superestima o cap).
        "custo_cap_atm_s": None,
        "origem_cap_atm": None,
        "custo_med_s": comp_med["run_s"] if comp_med else bal.get("med_total_s"),
        "custo_conectores_s": t_conectores,
        "espera_conectores_s": t_espera_con,
        "teto_por_campo_por_troca_s": teto,
        "gargalo_c1": None,
        "mais_caro_c1": None,
    }
    # As linhas por passo vêm do log do PET 0; o Run do mesmo PET, quando
    # há tabelas por PET, evita somar ao cap o desequilíbrio entre PETs.
    run_atm_pet0 = (por_pet.get(0, {}).get(comp_atm["comp"]) if comp_atm else None)
    decomp["run_mpas_c1_pet0_s"] = run_atm_pet0
    for run, base, origem in (
            (run_atm_pet0, trab_c1, "Run(MPAS, PET 0) − trabalho do MPAS em C1"),
            (run_atm_c1, trab_c1, "Run(MPAS, PET mais lento) − trabalho do MPAS em C1"),
            (run_atm_c1, trab_c0, "Run(MPAS, PET mais lento) − trabalho do MPAS em C0"),
            (run_atm_c1, integ_c0, "Run(MPAS) − integração de C0 (superestima)")):
        if run and base:
            decomp["custo_cap_atm_s"] = run - base
            decomp["origem_cap_atm"] = origem
            break
    if decomp["parede_c0_s"] and decomp["parede_c1_s"]:
        decomp["sobrecusto_acoplamento_s"] = decomp["parede_c1_s"] - decomp["parede_c0_s"]
    tot = {k: bal.get(f"{k}_total_s") for k in ("atm", "ocn", "ice")}
    # A vegetação de C2 roda nos PETs da atmosfera, depois dela
    comp_veg = next((r for r in linhas_comp if r["comp"].upper() == "VEG"), None)
    if comp_veg and tot["atm"]:
        tot["atm"] += comp_veg["run_s"]
    if any(tot.values()):
        decomp["gargalo_c1"] = max((v or 0, k) for k, v in tot.items())[1]
        decomp["atm_parada_frac"] = bal.get("atm_idle_frac")
    custos = [(r["pet_s"], r["comp"]) for r in linhas_comp
              if r.get("pet_s") and r["comp"].upper() in PETS_CHAVE and r["comp"].upper() != "MED"]
    if custos:
        decomp["mais_caro_c1"] = max(custos)[1]

    resultado = {
        "versao_extrator": VERSAO,
        "benchmark_info": info,
        "passos_acoplamento": steps,
        "decomposicao": decomp,
        "componentes_c1": linhas_comp,
        "conectores_c1": linhas_con,
        "etapas_med_c1": etapas_med,
        "interpolacoes_c1": interp,
        "etapas_cap_atm_c1": etapas_atm,
        "balanceamento_c1": bal,
        "timers_mpas_c0": {k: v[0] for k, v in timers_c0.items()},
        "timers_mpas_c1": {k: v[0] for k, v in timers_c1.items()},
        "situacao_timers_mpas": {"c0": sit_timers_c0, "c1": sit_timers_c1},
        "passos_mpas": {"c0": passos_c0, "c1": passos_c1},
        "perfil": str(perfil),
        "tabelas_por_pet": fonte_por_pet,
    }
    (saida / "custo_base.json").write_text(json.dumps(resultado, indent=2, ensure_ascii=False))

    # ---- relatório
    L: List[str] = []
    L.append("# Custo base do acoplamento: C0 (MONAN-A sozinho) x C1 (acoplado)\n")
    L.append(f"Gerado por `extrai_custo_base.py` v{VERSAO}. Passos de acoplamento: {steps or 'N/D'}.\n")
    if info:
        L.append(f"Revisão: `{info.get('revisao', '?')}`. PETs: C0 = {info.get('npes_c0')}, "
                 f"C1 = {info.get('npes_c1')} ({info.get('atm_pet_count')} + "
                 f"{info.get('ocn_pet_count')} + {info.get('ice_pet_count')}). "
                 f"Período {info.get('start_date')} a {info.get('stop_date')}.\n")
    L.append("## 1. Decomposição\n")
    L.append("| Grandeza | Tempo (s) | Origem |")
    L.append("| --- | ---: | --- |")
    L.append(f"| C0: tempo total do MPAS | {fmt(decomp['parede_c0_s'])} | {decomp['origem_parede_c0']} |")
    L.append(f"| C0: mpiexec (referência) | {fmt(decomp['mpiexec_c0_s'])} | inclui o lançamento do MPI; não entra nas diferenças |")
    L.append(f"| C0: integração no tempo | {fmt(integ_c0)} | soma de `Timing for integration step` no PET 0 (ou timer `time integration`) |")
    L.append(f"| C1: integração no tempo | {fmt(integ_c1)} | idem; deve ficar próxima de C0 (S7) |")
    L.append(f"| C0: diagnóstico + saída do MPAS | {fmt(_soma(decomp['diagnostico_mpas_c0_s'], decomp['saida_mpas_c0_s']))} | somas de `Timing for diagnostic computation` e `Timing for stream output` |")
    L.append(f"| C1: diagnóstico + saída do MPAS | {fmt(_soma(decomp['diagnostico_mpas_c1_s'], decomp['saida_mpas_c1_s']))} | idem |")
    L.append(f"| C1: Run da atmosfera (PET mais lento) | {fmt(run_atm_c1)} | perfil do ESMF |")
    L.append(f"| C1: Run da atmosfera (PET 0) | {fmt(decomp['run_mpas_c1_pet0_s'])} | tabela por PET; mesmo PET do log do MPAS |")
    L.append(f"| C1: cap da atmosfera | {fmt(decomp['custo_cap_atm_s'])} | {decomp['origem_cap_atm'] or 'N/D'} |")
    L.append(f"| C1: mediador (Run) | {fmt(decomp['custo_med_s'])} | perfil do ESMF |")
    L.append(f"| C1: conectores, transferência (soma) | {fmt(t_conectores)} | perfil do ESMF, sem a espera |")
    L.append(f"| C1: espera dentro dos conectores (soma) | {fmt(t_espera_con)} | máximo − transferência |")
    L.append(f"| C1: tempo total do esmApp (`{drv.nome if drv else '?'}`) | {fmt(decomp['parede_c1_s'])} | perfil do ESMF |")
    L.append(f"| C1 − C0: sobrecusto do acoplamento | {fmt(decomp['sobrecusto_acoplamento_s'])} | `[ESMF]` de C1 − tempo total de C0 |")
    L.append("")
    if decomp.get("gargalo_c1"):
        L.append(f"Componente mais lento em tempo de execução (wall-clock time) em C1 (o que faz os outros "
                 f"esperarem, segundo o analisa_balanceamento_pets.py): "
                 f"**{decomp['gargalo_c1'].upper()}**; fração do tempo em que a atmosfera "
                 f"fica parada: {fmt((decomp.get('atm_parada_frac') or 0) * 100, 1)} %.\n")
    if decomp.get("mais_caro_c1"):
        L.append(f"Componente de maior custo computacional (Run × PETs, seção 2): "
                 f"**{decomp['mais_caro_c1'].upper()}**. O mais lento e o de maior custo podem "
                 f"diferir: o tempo de execução depende de quantos PETs cada componente "
                 f"recebeu.\n")
    L.append(f"Log do MPAS: C0, {sit_timers_c0}; C1, {sit_timers_c1}. Os dois "
             "experimentos devem ter o mesmo número de passos (S1).\n")
    L.append("## 2. Componentes em C1\n")
    L.append("| Componente | Run (s) | Chamadas | Por troca (s) | Por passo (s) | Init (s) | PETs | Run × PETs (PET·s) |")
    L.append("| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |")
    for r in linhas_comp:
        L.append(f"| {r['comp']} | {fmt(r['run_s'])} | {int(r['chamadas_run'])} | "
                 f"{fmt(r['por_troca_s'], 4)} | {fmt(r['por_passo_s'], 4)} | {fmt(r['init_s'])} | "
                 f"{r.get('pets') or 'N/D'} | {fmt(r.get('pet_s'), 0)} |")
    L.append("\n## 3. Conectores em C1\n")
    L.append("| Conector | Chamadas | Máximo (s) | PET do máximo | Mínimo (s) | PET do mínimo | "
             "Máximo na origem (s) | Transferência (s) | Espera (s) | Por troca (s) | Campos | "
             "Por campo e troca (s) |")
    L.append("| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |")
    for r in linhas_con:
        L.append(f"| {r['comp']} | {int(r['chamadas_run'])} | {fmt(r['run_max_s'], 4)} | "
                 f"{_pet_txt(r['pet_max'], r['grupo_max'])} | {fmt(r['run_min_s'], 4)} | "
                 f"{_pet_txt(r['pet_min'], r['grupo_min'])} | {fmt(r.get('max_origem_s'), 4)} | "
                 f"{fmt(r['transferencia_s'], 4)} | "
                 f"{fmt(r['espera_s'], 4)} | {fmt(r['por_troca_s'], 6)} | {r['n_campos'] or 'N/D'} | "
                 f"{fmt(r['por_campo_por_troca_s'], 6)} |")
    fontes = sorted({r["fonte_transferencia"] for r in linhas_con})
    L.append("\nNo modo concorrente, o mediador ocupa todos os PETs, e um PET que termina o "
             "seu componente antes fica parado dentro do conector seguinte até os dados "
             "chegarem. O máximo entre PETs inclui essa espera. Com as tabelas por PET, a "
             "transferência é o acréscimo do conector no caminho crítico: o maior tempo de "
             "saída (trabalho anterior mais conector) menos a chegada do último PET; o "
             "máximo na origem inclui também o desequilíbrio entre os PETs da origem. A "
             "espera é o máximo menos a transferência. Tabelas por PET lidas: "
             + fonte_por_pet + ". Origem da transferência: "
             + "; ".join(fontes) + ".\n")
    L.append("Maior custo de transferência por campo e por troca: "
             f"{fmt(teto, 6)} s"
             + ("" if teto is not None else
                " (falta o número de campos, do log do PET 0)")
             + ". O custo por campo supõe custo igual para todos os campos de um conector "
             "(SUPOSIÇÃO S6). Sem as tabelas por PET, a transferência dos conectores "
             "X-TO-MED é um piso e a dos MED-TO-X é um teto.\n")
    L.append("## 4. Etapas do mediador em C1\n")
    if etapas_med:
        t_med = decomp["custo_med_s"] or 0.0
        L.append("| Etapa | Tempo (s) | Chamadas | Por troca (s) | Fração do MED |")
        L.append("| --- | ---: | ---: | ---: | ---: |")
        for e in etapas_med:
            fr = f"{100 * e['tempo_s'] / t_med:.1f} %" if t_med else "N/D"
            L.append(f"| {e['regiao']} | {fmt(e['tempo_s'])} | {int(e['chamadas'])} | "
                     f"{fmt(e['por_chamada_s'], 5)} | {fr} |")
        soma = sum(e["tempo_s"] for e in etapas_med)
        L.append(f"\nO restante do MED ({fmt(t_med - soma)} s) são as etapas só locais e o "
                 "trabalho do NUOPC em torno da fase. Os tempos são os do PET mais lento de "
                 "cada região, e por isso a soma é aproximada.\n")
    else:
        L.append("Sem regiões 'MED:' no perfil: o binário não tem a instrumentação do "
                 "coupler_trace, ou C1 rodou sem ESMF_RUNTIME_PROFILE=ON.\n")
    L.append("## 5. Interpolações por campo dentro do mediador em C1\n")
    if interp:
        L.append("| Rota | Campos (origem>destino) | Dentro de | Tempo (s) | Chamadas | Por chamada (s) |")
        L.append("| --- | --- | --- | ---: | ---: | ---: |")
        for e in interp:
            L.append(f"| {e['rota']} | `{e['campos']}` | {e['dentro_de']} | {fmt(e['tempo_s'])} | "
                     f"{int(e['chamadas'])} | {fmt(e['por_chamada_s'], 6)} |")
        L.append("")
    else:
        L.append("Sem regiões 'regrid:' no perfil.\n")
    L.append("## 6. Etapas do cap da atmosfera em C1\n")
    if etapas_atm:
        L.append("| Etapa | Tempo do PET mais lento (s) | Chamadas | Por chamada (s) |")
        L.append("| --- | ---: | ---: | ---: |")
        for e in etapas_atm:
            L.append(f"| {e['regiao']} | {fmt(e['tempo_s'])} | {int(e['chamadas'])} | "
                     f"{fmt(e['por_chamada_s'], 5)} |")
        L.append("\n`ATM:import` inclui a gravação do diagnóstico monan2_import, feita pelo "
                 "PET 0. `ATM:veg_import` vem logo depois, e nela os outros PETs esperam "
                 "o PET 0: o tempo do PET mais lento inclui essa espera (o custo por campo "
                 "da vegetação sai de extrai_custo_veg.py).\n")
    else:
        L.append("Sem regiões 'ATM:' no perfil: o binário é anterior à instrumentação do "
                 "cap da atmosfera.\n")
    (saida / "custo_base.md").write_text("\n".join(L))
    print("\n".join(L))
    print(f"\n[saídas] {saida / 'custo_base.md'}, custo_base.json, custo_base_regioes.csv")
    return 0


if __name__ == "__main__":
    sys.exit(main())
