#!/usr/bin/env python3
"""mede_rota_oceano.py: o que a rota atm2ocn perde ao usar um só ponto por célula.

A rota atm2ocn leva a cada célula do oceano o valor do ponto mais próximo da
grade de troca. Este script lê os mom6_import_*.nc já gravados (campos na grade
de troca, antes da rota) e o ocean_hgrid.nc, e compara, em cada célula do
oceano, esse valor com a média do campo na área da célula, que é o que um método
conservativo daria. Não roda o modelo nem altera arquivos.

Colunas, só nas células cobertas inteiramente por caixas de mar:
  media_area   média global da média na área de cada célula
  vies         média global de (mais próximo - média na área): erro do total
  rms          RMS dessa diferença, célula a célula
  desvio_area  desvio padrão espacial da média na área (escala do RMS)

Costa: o mediador zera os fluxos nas caixas de terra antes da rota, que não usa
máscara. O vizinho mais próximo quase nunca pega uma dessas caixas; a média na
área pega, e o fluxo da célula costeira cai na proporção da terra. A última
tabela mede essa perda nas células de mar com alguma caixa de terra, na média
do período. A perda vale para o método conservativo, qualquer que seja o método
com que a rodada foi feita, e sem a correção que o mediador faz depois da rota
(average_fluxes_over_sea, em med_export.F90): é o tamanho do erro que ela tira.

Uso: module load cray-python
     python3 mede_rota_oceano.py DIR_RODADA [DIR_RODADA ...] [--hgrid ARQ]

INPE / CGCT / DIMNT, GT Acoplamento de Modelos
"""
import argparse
import subprocess
import sys
import tempfile
from pathlib import Path
from typing import Dict, Tuple

import numpy as np
from scipy.io import netcdf_file

LIMITE = 1.0e19          # acima disso, em módulo, é _FillValue
PONTOS = 8               # pontos por lado em cada quarto de célula
CAMPOS = ("Foxx_taux", "Foxx_tauy", "Foxx_sen", "Foxx_evap", "Foxx_lwnet",
          "Foxx_swnet_vdr", "Foxx_swnet_idr", "Faxa_rain", "Sa_pslv", "So_t")
ONDA_CURTA = ("Foxx_swnet_vdr", "Foxx_swnet_vdf", "Foxx_swnet_idr", "Foxx_swnet_idf")
LV = 2.5e6               # calor latente de evaporação [J/kg]


def le_netcdf(arq: Path, nomes: Tuple[str, ...]) -> Dict[str, np.ndarray]:
    """Variáveis de arq; um arquivo NetCDF-4 é convertido antes, numa cópia temporária."""
    with open(arq, "rb") as f:
        classico = f.read(3) == b"CDF"
    with tempfile.TemporaryDirectory() as tmp:
        origem = arq
        if not classico:
            origem = Path(tmp) / "classico.nc"
            try:
                subprocess.run(["nccopy", "-k", "nc6", str(arq), str(origem)], check=True)
            except (OSError, subprocess.CalledProcessError) as erro:
                sys.exit(f"ERRO: {arq} é NetCDF-4 e o nccopy falhou ({erro}); carregue os "
                         "módulos com run/setenv-gnu.bash")
        with netcdf_file(str(origem), "r", mmap=False) as nc:
            return {n: np.array(nc.variables[n][:], dtype="f8").squeeze()
                    for n in nomes if n in nc.variables}


def vetor(lon: np.ndarray, lat: np.ndarray) -> np.ndarray:
    """Vetor unitário (..., 3) de longitude e latitude em graus."""
    lo, la = np.radians(lon), np.radians(lat)
    return np.stack([np.cos(la) * np.cos(lo), np.cos(la) * np.sin(lo), np.sin(la)], axis=-1)


def caixa(v: np.ndarray, forma: Tuple[int, int]) -> np.ndarray:
    """Índice linear da caixa da grade de troca (lat, lon) que contém cada ponto.
    A grade tem a primeira longitude em lon0 = 0."""
    ny, nx = forma
    lat = np.degrees(np.arcsin(np.clip(v[..., 2] / np.linalg.norm(v, axis=-1), -1, 1)))
    lon = np.degrees(np.arctan2(v[..., 1], v[..., 0])) % 360.0
    j = np.clip(((lat + 90.0) * ny / 180.0).astype(int), 0, ny - 1)
    return j * nx + np.clip((lon * nx / 360.0).astype(int), 0, nx - 1)


def pontos_da_celula(x: np.ndarray, y: np.ndarray) -> Tuple[np.ndarray, np.ndarray, np.ndarray]:
    """Centros (célula, 3), pontos internos (célula, ponto, 3) e pesos de área
    (célula, ponto) das células T, a partir do supergrid."""
    v = vetor(x, y)
    a, b, c, d = v[:-1, :-1], v[:-1, 1:], v[1:, 1:], v[1:, :-1]
    area = 0.5 * np.linalg.norm(np.cross(c - a, d - b), axis=-1)
    t = (np.arange(PONTOS) + 0.5) / PONTOS
    pts = np.stack([(1 - q) * ((1 - p) * a + p * b) + q * ((1 - p) * d + p * c)
                    for q in t for p in t], axis=2)
    ny, nx = area.shape[0] // 2, area.shape[1] // 2
    quartos = [(slice(k, None, 2), slice(m, None, 2)) for k in (0, 1) for m in (0, 1)]
    internos = np.concatenate([pts[q].reshape(ny * nx, -1, 3) for q in quartos], axis=1)
    pesos = np.concatenate([np.repeat(area[q].reshape(-1, 1), PONTOS ** 2, axis=1)
                            for q in quartos], axis=1)
    return v[1::2, 1::2].reshape(-1, 3), internos, pesos


def calor(dados: Dict[str, np.ndarray], mar: np.ndarray) -> np.ndarray:
    """Onda curta absorvida e calor líquido [W/m2], com zero nas caixas de terra,
    como o mediador os manda à rota."""
    curta = sum(dados[n] for n in ONDA_CURTA).ravel()
    liquido = curta + (dados["Foxx_lwnet"] + dados["Foxx_sen"] + LV * dados["Foxx_evap"]).ravel()
    return np.where(mar, np.stack([curta, liquido]), 0.0)


def costa(fluxos: np.ndarray, mar: np.ndarray, perto: np.ndarray, dentro: np.ndarray,
          pesos: np.ndarray) -> None:
    """Perda dos fluxos nas células de mar com caixas de terra, pela média na área."""
    area = pesos.sum(axis=1)
    parte_mar = (pesos * mar[dentro]).sum(axis=1) / area
    no_mar = mar[perto]
    c = no_mar & (parte_mar < 0.999)
    print(f"\nCélulas de mar com alguma caixa de terra: {c.sum()} de {no_mar.sum()} "
          f"({100 * c.sum() / no_mar.sum():.1f} %).")
    if not c.any():
        return
    terra = 100 * (1 - parte_mar[c])
    print("Parte de terra nelas: mediana {:.1f} %, percentil 90 {:.1f} %, máximo {:.1f} %.".format(
        *np.percentile(terra, [50, 90, 100])))
    print("\n| fluxo [W/m2] | media_costa | perda_costa | pior_celula | perda_global |\n"
          "| --- | ---: | ---: | ---: | ---: |")
    for nome, f in zip(("onda curta", "calor líquido"), fluxos):
        com_zeros = (pesos[c] * f[dentro[c]]).sum(axis=1) / area[c]
        perda = com_zeros - com_zeros / parte_mar[c]
        print(f"| {nome} | {np.average(com_zeros / parte_mar[c], weights=area[c]):.4g} | "
              f"{np.average(perda, weights=area[c]):.3g} | {perda[np.abs(perda).argmax()]:.3g} | "
              f"{(perda * area[c]).sum() / area[no_mar].sum():.3g} |")


def mede(rodada: Path, hgrid: Path) -> None:
    arquivos = sorted(rodada.glob("*/mom6_import_*.nc"))
    if not arquivos:
        sys.exit(f"ERRO: nenhum */mom6_import_*.nc em {rodada}")
    grade = le_netcdf(hgrid, ("x", "y"))
    centro, internos, pesos = pontos_da_celula(grade["x"], grade["y"])
    area = pesos.sum(axis=1)

    eixos = le_netcdf(arquivos[0], ("lat", "lon"))
    forma = (eixos["lat"].size, eixos["lon"].size)
    meio = 180.0 / forma[1]
    if abs(eixos["lon"][0] - meio) > 1e-3 or abs(eixos["lat"][0] + 90.0 - 90.0 / forma[0]) > 1e-3:
        sys.exit(f"ERRO: eixos inesperados em {arquivos[0]}")
    perto, dentro = caixa(centro, forma), caixa(internos, forma)

    soma: Dict[str, list] = {}
    terra, fluxos, mar = [], [], None
    for arq in arquivos:
        dados = le_netcdf(arq, CAMPOS + ONDA_CURTA + ("Sx_omask",))
        if "Sx_omask" in dados:
            mar = dados["Sx_omask"].ravel() >= 0.5
            no_mar = mar[perto]
            parte = (pesos * ~mar[dentro]).sum(axis=1)
            terra.append(parte[no_mar].sum() / area[no_mar].sum())
            if {*ONDA_CURTA, "Foxx_lwnet", "Foxx_sen", "Foxx_evap"} <= dados.keys():
                fluxos.append(calor(dados, mar))
        for campo in CAMPOS:
            if campo not in dados:
                continue
            f = np.where(np.abs(dados[campo]) < LIMITE, dados[campo], np.nan).ravel()
            media = (pesos * f[dentro]).sum(axis=1) / area
            bons = np.isfinite(media)
            if not bons.any():
                continue
            w, m, dif = area[bons] / area[bons].sum(), media[bons], (f[perto] - media)[bons]
            mg = (w * m).sum()
            soma.setdefault(campo, []).append([mg, (w * dif).sum(), np.sqrt((w * dif ** 2).sum()),
                                               np.sqrt((w * (m - mg) ** 2).sum())])

    caixas = np.mean([np.unique(linha).size for linha in dentro])
    print(f"\n### {rodada}\n\nGrade de troca {forma[1]} x {forma[0]}, {len(arquivos)} horários. "
          f"Cada célula do oceano toca em média {caixas:.1f} caixas e usa 1.")
    if terra:
        print(f"Caixas de terra na área das células de mar: {100 * np.mean(terra):.2f} %.")
    print("\n| campo | media_area | vies | rms | desvio_area | rms/desvio |\n"
          "| --- | ---: | ---: | ---: | ---: | ---: |")
    for campo, linhas in soma.items():
        mg, vies, rms, desvio = np.mean(linhas, axis=0)
        razao = f"{100 * rms / desvio:.1f} %" if desvio > 0 else "-"
        print(f"| {campo} | {mg:.5g} | {vies:.3g} | {rms:.3g} | {desvio:.4g} | {razao} |")
    if fluxos:
        costa(np.mean(fluxos, axis=0), mar, perto, dentro, pesos)


def main() -> None:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("rodada", type=Path, nargs="+")
    p.add_argument("--hgrid", type=Path, help="padrão: INPUT/ocean_hgrid.nc de cada rodada")
    a = p.parse_args()
    for rodada in a.rodada:
        mede(rodada, a.hgrid or rodada / "INPUT" / "ocean_hgrid.nc")


if __name__ == "__main__":
    main()
