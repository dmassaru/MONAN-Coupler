# Custo de um campo no cap da atmosfera

`mede_campo` é um programa MPI pequeno, sem o MONAN-A e sem o oceano. Ele usa as rotinas reais do cap (`state_set_fields`, das células para a grade, e `state_get_fields`, da grade para as células), com 163.842 células sintéticas quase uniformes, repartidas em blocos compactos. Mede seis campos numa só troca, como no acoplado, e os mesmos seis um por troca. Confere que os valores das duas formas são iguais, bit a bit.

Serve para ver, em um job curto, como o custo de um campo varia com a grade de troca e com o número de PETs.

## Uso na Jaci

Com o ambiente de `run/setenv-gnu.bash` carregado:

```bash
bash tools/benchmark/custo-campo/roda.bash $REF/custo-campo-novo      # compila e submete um job
python3 tools/benchmark/custo-campo/resume_custo_campo.py $REF/custo-campo-novo/custo_campo.txt
```

O job usa 8 nós e no máximo 20 minutos. São dez rodadas: 1° e 0,5°, cada uma com 128, 256, 512 e 1024 PETs (128 por nó) e com 512 PETs a 64 por nó. Não é preciso recompilar o acoplador.

As células são sintéticas, e uma barreira alinha os PETs antes de cada medida. Por isso os tempos podem diferir dos do acoplado.

## Por que a troca passou a ser agrupada

Com a troca em 0,5° e 512 PETs na atmosfera (60 km), cada campo de vegetação custava 9,7 ms por troca na ida (células para a grade) e 5,3 ms na volta. Com 1° e 128 PETs (120 km) eram 1,0 e 0,4 ms. Essas rodadas mudaram a grade, a malha e o número de PETs ao mesmo tempo, e não separavam as causas.

A primeira versão deste teste (commit `8590785`) separou. Ela media o cap anterior, que trocava um campo por vez, e um protótipo da troca agrupada. Na Jaci (02/01/2027, job 939759), dez rodadas completas, protótipo igual ao cap bit a bit. Tempos em ms por campo:

| Grade | PETs | PETs por nó | Ida, cap anterior | Ida, protótipo | Volta, cap anterior | Volta, protótipo |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1° | 128 | 128 | 1,10 | 0,65 | 0,43 | 0,18 |
| 1° | 256 | 128 | 1,18 | 0,65 | 0,75 | 0,17 |
| 1° | 512 | 128 | 1,26 | 0,68 | 1,85 | 0,18 |
| 1° | 512 | 64 | 1,19 | 0,63 | 1,70 | 0,17 |
| 1° | 1024 | 128 | 1,86 | 0,91 | 4,59 | 0,41 |
| 0,5° | 128 | 128 | 10,58 | 2,10 | 4,85 | 1,07 |
| 0,5° | 256 | 128 | 10,83 | 1,92 | 5,07 | 0,82 |
| 0,5° | 512 | 128 | 11,23 | 1,95 | 6,02 | 0,89 |
| 0,5° | 512 | 64 | 10,58 | 1,73 | 5,89 | 0,90 |
| 0,5° | 1024 | 128 | 11,12 | 2,09 | 8,58 | 1,27 |

1. **Na ida, o que pesava era a grade.** De 1° para 0,5° são 4 vezes mais pontos, e o custo subia 9 vezes. De 128 para 512 PETs, só 6 %. Com 0,5° e 512 PETs, as maiores etapas eram o preenchimento das caixas vazias (3,5 ms), a soma local por caixa (2,1), a difusão da grade inteira a todos os PETs (1,9) e a soma no PET 0 (1,6).
2. **Na volta, pesavam a grade e o número de PETs.** A reunião no PET 0 ia de 0,6 ms com 128 PETs a 4,3 ms com 1024.
3. **Não era disputa de memória no nó.** Com 64 PETs por nó em vez de 128, quase nada mudava.

O cap passou a usar a troca agrupada (`src/caps/atmos/mpas_grid_exchange.F90`): o que só depende da posição das células é calculado uma vez, na inicialização; os campos vão juntos na mesma mensagem; e cada PET envia e recebe só os pontos que usa. No acoplado, medido na Jaci com 0,5° e 512 PETs, o custo da vegetação no cap caiu quase 9 vezes: de 25,6 para 2,9 s por dia com 6 campos em cada sentido a cada 300 s (`../escala-mpas/README.md`, seção 6.4).
