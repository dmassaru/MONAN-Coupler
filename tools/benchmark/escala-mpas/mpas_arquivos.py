"""mpas_arquivos: leitura e edição dos arquivos de configuração do MPAS.

Funções comuns aos scripts deste diretório: cabeçalho NetCDF (pelo ncdump, sem
depender do módulo netCDF4), namelist, streams e arquivo intermediário do WPS.

INPE / CGCT / DIMNT, GT Acoplamento de Modelos
"""
import re
import shutil
import struct
import subprocess
import sys
import xml.etree.ElementTree as ET
from pathlib import Path
from typing import Dict, List, NamedTuple, Optional, Set

# Mesmos módulos do C0 (custo-base/roda-c0-mpas.sh).
MODULOS = """module purge
module load PrgEnv-gnu craype-x86-turin cray-hdf5-parallel/1.14.3.3 \\
            cray-netcdf-hdf5parallel/4.9.0.15 cray-parallel-netcdf/1.12.3.15 \\
            xpmem/0.2.119-1.3_gef379be13330 cray-pals METIS/5.1.0"""


def morre(msg: str) -> None:
    sys.stdout.flush()   # com "2>&1 | tee", o erro sairia antes do resto
    print(f"\nERRO: {msg}", file=sys.stderr)
    sys.exit(1)


def ok(msg: str) -> None:
    print(f"   OK      {msg}")


def info(msg: str) -> None:
    print(f"   INFO    {msg}")


def aviso(msg: str) -> None:
    print(f"   AVISO   {msg}")


# ---------------------------------------------------------------------------
# NetCDF, pelo ncdump
# ---------------------------------------------------------------------------
class Cabecalho(NamedTuple):
    dims: Dict[str, int]
    variaveis: Set[str]
    atributos: Dict[str, str]   # atributos globais, sem aspas


def _ncdump(*args: str) -> str:
    if shutil.which("ncdump") is None:
        morre("ncdump não encontrado; carregue os módulos com run/setenv-gnu.bash")
    r = subprocess.run(["ncdump", *args], stdout=subprocess.PIPE,
                       stderr=subprocess.PIPE, universal_newlines=True)
    if r.returncode != 0:
        morre(f"ncdump {' '.join(args)}: {r.stderr.strip()}")
    return r.stdout


def le_cabecalho(arq: Path) -> Cabecalho:
    dims: Dict[str, int] = {}
    variaveis: Set[str] = set()
    atrib: Dict[str, str] = {}
    for linha in _ncdump("-h", str(arq)).splitlines():
        m = re.match(r"^\t(\w+) = (?:UNLIMITED ; // \()?(\d+)", linha)
        if m:
            dims[m.group(1)] = int(m.group(2))
            continue
        m = re.match(r"^\t(?:char|byte|short|int|int64|float|double) (\w+)", linha)
        if m:
            variaveis.add(m.group(1))
            continue
        m = re.match(r"^\t\t:(\w+) = (.*) ;$", linha)
        if m:
            atrib[m.group(1)] = m.group(2).strip()
    return Cabecalho(dims, variaveis, atrib)


def le_texto(arq: Path, variavel: str) -> str:
    """Primeiro valor de uma variável de caracteres (xtime, mminlu)."""
    dados = _ncdump("-v", variavel, str(arq)).split("data:", 1)[-1]
    m = re.search(r'"([^"]*)"', dados)
    return m.group(1).strip() if m else ""


def valor_fortran(atributo: str) -> str:
    """Valor de um atributo do ncdump na forma do namelist."""
    if atributo.startswith('"'):
        texto = atributo.strip('"').strip()
        if texto in ("YES", "NO"):   # como o MPAS grava os lógicos
            return "true" if texto == "YES" else "false"
        return f"'{texto}'"
    return re.sub(r"(?<=[\d.])[fLs]$", "", atributo)


def malha_do_nome(arq: Path) -> str:
    """x1.163842.init.nc -> x1.163842"""
    m = re.match(r"^(x\d+\.\d+)\.", arq.name)
    if not m:
        morre(f"{arq.name}: o nome deve começar com x1.<número de células>.")
    return m.group(1)


def confere_celulas(arq: Path, cab: Cabecalho, malha: str) -> int:
    n = cab.dims.get("nCells", 0)
    if n != int(malha.split(".")[1]):
        morre(f"{arq}: nCells = {n}, mas o nome diz {malha}")
    return n


# ---------------------------------------------------------------------------
# Namelist
# ---------------------------------------------------------------------------
def _re_chave(chave: str):
    return re.compile(rf"^(\s*{chave}\s*=\s*)([^!\n]*?)(\s*(?:!.*)?)$", re.M | re.I)


def nml_le(texto: str, chave: str) -> Optional[str]:
    m = _re_chave(chave).search(texto)
    return m.group(2).strip().rstrip(",").strip("'\"") if m else None


def nml_troca(texto: str, chave: str, valor: str) -> str:
    novo, n = _re_chave(chave).subn(lambda m: m.group(1) + valor + m.group(3), texto)
    if n != 1:
        morre(f"namelist: {chave} aparece {n} vezes (esperado: 1)")
    return novo


def nml_chaves(texto: str) -> List[str]:
    return re.findall(r"^\s*(config_\w+)\s*=", texto, re.M)


# ---------------------------------------------------------------------------
# Streams
# ---------------------------------------------------------------------------
def streams_troca(texto: str, nome: str, atributo: str, valor: str) -> str:
    """Troca um atributo de um stream, sem tocar no resto do arquivo."""
    achou = 0

    def no_stream(m):
        nonlocal achou
        bloco = m.group(0)
        if not re.search(rf'\bname\s*=\s*"{nome}"', bloco):
            return bloco
        bloco, n = re.subn(rf'(\b{atributo}\s*=\s*")[^"]*"',
                           lambda a: a.group(1) + valor + '"', bloco)
        achou += n
        return bloco

    novo = re.sub(r"<(?:immutable_)?stream\s[^>]*>", no_stream, texto)
    if achou != 1:
        morre(f'streams: {atributo} do stream "{nome}" aparece {achou} vezes (esperado: 1)')
    return novo


def streams_le(texto: str) -> List[Dict[str, str]]:
    try:
        raiz = ET.fromstring(texto.strip())
    except ET.ParseError as e:
        morre(f"arquivo de streams inválido: {e}")
    return [dict(s.attrib) for s in raiz if s.tag in ("stream", "immutable_stream")]


def segundos(intervalo: str) -> Optional[int]:
    """'1_06:00:00', '00:30:00', '30:00' ou '3600' em segundos; None se o
    valor não é um intervalo (none, initial_only, ...)."""
    m = re.match(r"^(?:(\d+)_)?(\d+(?::\d+){0,2})$", intervalo.strip())
    if not m:
        return None
    s = 0
    for parte in m.group(2).split(":"):
        s = 60 * s + int(parte)
    return s + 86400 * int(m.group(1) or 0)


# ---------------------------------------------------------------------------
# Arquivo intermediário do WPS (versão 5): registros sequenciais do Fortran,
# em big-endian. Cada campo tem 5: versão, cabeçalho, projeção, vento, dados.
# ---------------------------------------------------------------------------
class CampoWps(NamedTuple):
    data: str
    nome: str
    nivel: float
    nx: int
    ny: int


_CAB_WPS = struct.Struct(">24sf32s9s25s46sf3i")


def le_intermediario(arq: Path) -> List[CampoWps]:
    campos: List[CampoWps] = []
    tamanho_arq = arq.stat().st_size
    with arq.open("rb") as f:
        def registro(le: bool) -> bytes:
            marca = f.read(4)
            n = struct.unpack(">i", marca)[0] if len(marca) == 4 else -1
            if n < 0 or f.tell() + n + 4 > tamanho_arq:
                morre(f"{arq}: não é um arquivo intermediário do WPS completo, em big-endian")
            dados = f.read(n) if le else b""
            if not le:
                f.seek(n, 1)
            if f.read(4) != marca:
                morre(f"{arq}: registro corrompido")
            return dados

        while f.tell() < tamanho_arq:
            versao = registro(True)
            if versao != struct.pack(">i", 5):
                morre(f"{arq}: versão do formato intermediário diferente de 5")
            cab = registro(True)
            if len(cab) != _CAB_WPS.size:
                morre(f"{arq}: cabeçalho de campo com {len(cab)} bytes")
            v = _CAB_WPS.unpack(cab)
            campos.append(CampoWps(v[0].decode().strip(), v[3].decode().strip(), v[6], v[7], v[8]))
            for _ in range(3):
                registro(False)
    if not campos:
        morre(f"{arq} está vazio")
    return campos


def niveis_intermediario(campos: List[CampoWps]) -> int:
    """Níveis da temperatura: os isobáricos e o de superfície."""
    return len({c.nivel for c in campos if c.nome == "TT"})


def liga(origem: Path, destino: Path) -> None:
    destino.symlink_to(origem.resolve())
