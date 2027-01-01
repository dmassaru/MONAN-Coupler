#!/usr/bin/env python3
"""compara_troca.py: campos de duas rodadas acopladas com grades de troca diferentes.

Lê os arquivos de diagnóstico de mesmo nome das duas rodadas (mom6_import, na
grade de troca; monan2_import, na de grid_res_deg) e escreve, por campo, as
médias globais ponderadas pela área, o viés, o RMS da diferença e o desvio
padrão espacial da rodada de referência, que dá a escala do RMS. A grade mais
fina passa antes à da referência pela média dos blocos (2 x 2 de 0,5 para 1
grau). Pontos sem dado numa das rodadas ficam fora das duas. A diferença entre
as rodadas inclui a variabilidade do tempo, que cresce ao longo do dia: por
isso o primeiro horário sai numa tabela à parte.

Um horário em que um campo não tem nenhum dado fica fora da média dele. É o caso
do primeiro monan2_import: a atmosfera importa antes de o mediador exportar pela
primeira vez, a máscara (Sx_omask) ainda é zero e o arquivo sai todo como terra.
Esse arquivo é pulado. A coluna "horarios" traz quantos entraram na média.

O mom6_import é gravado na grade de troca, antes da rota atm2ocn: não mostra o
que chega a cada célula do oceano (ver mede_rota_oceano.py).

Uso: module load cray-python
     python3 compara_troca.py DIR_REFERENCIA DIR_TESTE

INPE / CGCT / DIMNT, GT Acoplamento de Modelos
"""
import argparse
import sys
from pathlib import Path
from typing import Dict, List, Tuple

import numpy as np
from scipy.io import netcdf_file

LIMITE = 1.0e19          # acima disso, em módulo, é _FillValue
COLUNAS = ("media_ref", "media_teste", "vies", "rms", "desvio_ref")


def le_campos(arq: Path) -> Dict[str, np.ndarray]:
    """Campos (lat, lon) do arquivo, com NaN onde não há dado, e a latitude."""
    with netcdf_file(str(arq), "r", mmap=False) as nc:
        campos = {n: np.array(v[:], dtype="f8").squeeze() for n, v in nc.variables.items()
                  if {"lat", "lon"} <= set(v.dimensions)}
        campos["lat"] = np.array(nc.variables["lat"][:], dtype="f8")
    return {n: np.where(np.abs(c) < LIMITE, c, np.nan) for n, c in campos.items()}


def reduz(campo: np.ndarray, forma: tuple) -> np.ndarray:
    """Média dos blocos de campo na grade de tamanho forma; um bloco com algum
    ponto sem dado fica sem dado."""
    if campo.shape == forma:
        return campo
    by, resto_y = divmod(campo.shape[0], forma[0])
    bx, resto_x = divmod(campo.shape[1], forma[1])
    if resto_y or resto_x or by == 0 or bx == 0:
        sys.exit(f"ERRO: {campo.shape} não é múltiplo de {forma}; ponha a grade mais "
                 "grossa como referência")
    return campo.reshape(forma[0], by, forma[1], bx).mean(axis=(1, 3))


def estatisticas(ref: np.ndarray, teste: np.ndarray, lat: np.ndarray) -> np.ndarray:
    """As COLUNAS de um campo, ponderadas pelo cosseno da latitude."""
    teste = reduz(teste, ref.shape)
    bons = np.isfinite(ref) & np.isfinite(teste)
    if not bons.any():
        return np.full(len(COLUNAS), np.nan)
    peso = np.broadcast_to(np.cos(np.radians(lat))[:, None], ref.shape)[bons]
    peso = peso / peso.sum()
    a, b = ref[bons], teste[bons]
    ma, mb = (peso * a).sum(), (peso * b).sum()
    return np.array([ma, mb, mb - ma, np.sqrt((peso * (b - a) ** 2).sum()),
                     np.sqrt((peso * (a - ma) ** 2).sum())])


def so_terra(campos: Dict[str, np.ndarray]) -> bool:
    """Arquivo gravado antes de a máscara do oceano chegar."""
    return "Sx_omask" in campos and not np.nanmax(campos["Sx_omask"]) > 0


def compara(ref: Path, teste: Path, nomes: List[str]) -> Tuple[List[str], Dict[str, np.ndarray]]:
    """Arquivos usados e, por campo, uma linha de estatísticas por arquivo."""
    usados: List[str] = []
    linhas: Dict[str, List[np.ndarray]] = {}
    for nome in nomes:
        a, b = le_campos(ref / nome), le_campos(teste / nome)
        if so_terra(a) or so_terra(b):
            continue
        usados.append(nome)
        for campo in sorted((a.keys() & b.keys()) - {"lat"}):
            linhas.setdefault(campo, []).append(estatisticas(a[campo], b[campo], a["lat"]))
    return usados, {campo: np.array(v) for campo, v in linhas.items()}


def tabela(titulo: str, dados: Dict[str, np.ndarray]) -> None:
    print(f"\n### {titulo}\n")
    print("| campo | " + " | ".join(COLUNAS) + " | horarios |")
    print("| --- |" + " ---: |" * (len(COLUNAS) + 1))
    for campo, linhas in dados.items():
        bons = linhas[np.isfinite(linhas).all(axis=1)]
        valores = bons.mean(axis=0) if len(bons) else np.full(len(COLUNAS), np.nan)
        print(f"| {campo} | " + " | ".join(f"{v:.5g}" for v in valores) + f" | {len(bons)} |")


def main() -> None:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("referencia", type=Path)
    p.add_argument("teste", type=Path)
    a = p.parse_args()

    achou = False
    for prefixo in ("mom6_import", "monan2_import"):
        listas = [{f.relative_to(d).as_posix() for f in d.glob(f"*/{prefixo}_*.nc")}
                  for d in (a.referencia, a.teste)]
        nomes = sorted(listas[0] & listas[1])
        if not nomes:
            print(f"AVISO: nenhum {prefixo}_*.nc em comum", file=sys.stderr)
            continue
        achou = True
        usados, dados = compara(a.referencia, a.teste, nomes)
        pulados = [Path(n).name for n in nomes if n not in usados]
        if pulados:
            print(f"\nSem dado do oceano, fora da comparação: {', '.join(pulados)}")
        if not usados:
            continue
        tabela(f"{prefixo}: primeiro horário ({Path(usados[0]).name})",
               {campo: linhas[:1] for campo, linhas in dados.items()})
        tabela(f"{prefixo}: média dos {len(usados)} horários", dados)
    if not achou:
        sys.exit("ERRO: nada a comparar")


if __name__ == "__main__":
    main()
