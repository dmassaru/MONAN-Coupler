#!/usr/bin/env python3
"""Tabela do custo por campo no cap, a partir de custo_campo.txt (roda.bash).

Uso: resume_custo_campo.py custo_campo.txt

Valores em ms por campo. A ida usa o PET mais lento, e a volta o mais rápido,
como o extrai_custo_veg.py. As etapas usam o mais lento. Código de saída 1 se
falta alguma rodada, se uma falhou ou se o protótipo difere do cap.
Escrito para o Python 3.6 da Jaci.
"""
import sys


def le(caminho):
    """Devolve ({(grade, pets, ppn): {etapa: (min, max)}}, problemas)."""
    casos, problemas, conferidos, atual, fim = {}, [], set(), None, False
    with open(caminho, encoding='utf-8', errors='replace') as arq:
        for linha in arq:
            c = linha.strip().split(';')
            if c[0] == 'RODADA':
                atual = (c[3], int(c[1]), int(c[2]))
                casos[atual] = {}
            elif c[0] == 'CAMPO' and atual:
                casos[atual][c[3]] = (float(c[4]), float(c[5]))
            elif c[0] == 'DIFERENTES' and atual:
                conferidos.add(atual)
                if int(c[4]) != 0:
                    problemas.append('protótipo difere do cap em %s: %s valores' % (atual, c[4]))
            elif c[0] == 'FALHOU':
                problemas.append('rodada falhou: ' + ' '.join(c[1:]))
            elif c[0] == 'FIM':
                fim = True
    problemas += ['rodada incompleta: %s' % (k,) for k in casos if k not in conferidos]
    if not fim:
        problemas.append('o job não chegou ao fim')
    return casos, problemas


def main():
    if len(sys.argv) != 2 or sys.argv[1] in ('-h', '--help'):
        print(__doc__)
        return 2
    casos, problemas = le(sys.argv[1])
    cabecalho = ['Grade', 'PETs', 'PETs/nó', 'Ida, cap', 'Ida, protótipo', 'Volta, cap', 'Volta, protótipo']
    etapas = sorted({e for c in casos.values() for e in c if e[-1] != '0' and e.split('_')[1].isdigit()})
    print('| ' + ' | '.join(cabecalho) + ' |')
    print('|' + ' ---: |' * len(cabecalho))
    validos = [(k, c) for k, c in casos.items() if 'volta_prototipo' in c]
    for (grade, pets, ppn), c in validos:
        valores = [c['ida_real'][1], c['ida_prototipo'][1], c['volta_real'][0], c['volta_prototipo'][0]]
        print('| %s | %d | %d | ' % (grade, pets, ppn) + ' | '.join('%.2f' % v for v in valores) + ' |')
    print('\n| Etapa | ' + ' | '.join('%s, %d, %d' % k for k, _ in validos) + ' |')
    print('|' + ' ---: |' * (len(validos) + 1))
    for e in etapas:
        print('| %s | ' % e + ' | '.join('%.2f' % c[e][1] for _, c in validos) + ' |')
    for p in problemas:
        print('ATENÇÃO: ' + p)
    if not problemas:
        print('\nTodas as %d rodadas completas; protótipo igual ao cap, bit a bit.' % len(casos))
    return 1 if problemas or not casos else 0


if __name__ == '__main__':
    sys.exit(main())
