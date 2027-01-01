# Escalabilidade do MONAN-A sozinho (C0) numa malha mais fina

INPE / CGCT / DIMNT, Grupo de Trabalho para Acoplamento de Modelos.

## 1. Para que serve

Mede quanto tempo o MONAN-A sozinho leva para simular um dia na malha de 60 km (`x1.163842`, 163 842 células), com 128, 256, 512 e 1024 PETs. O resultado confirma ou corrige a parcela da atmosfera na estimativa da janela de 2 horas (`../custo-base/README.md`, seção 10.4), que supõe escalabilidade ideal: 572 s por dia simulado com 128 PETs, divididos pelo número de vezes que se multiplicam os PETs.

O oceano, o gelo e o acoplador ficam fora. **Nada foi medido a 60 km até 31/12/2026.** Os scripts foram testados só com arquivos fictícios (`tests/scripts/confere-escala-mpas.bash`), não na Jaci.

## 2. O que muda em relação ao C0 de 120 km

| Item | 120 km (C0 atual) | 60 km |
| --- | ---: | ---: |
| malha | `x1.40962` | `x1.163842` |
| `config_dt` | 600 s | 300 s |
| `config_len_disp`, se não for zero | valor da base | 60 000 m |
| passos por dia | 144 | 288 |
| PETs | 128 | 128, 256, 512 e 1024 |

O executável, a física, os níveis verticais, a data inicial e as saídas são os do C0 de 120 km.

O passo de 300 s é 5 vezes o espaçamento em km, dentro da faixa de 5 a 6 vezes que o tutorial do MPAS recomenda como ponto de partida, e divide a hora exata.

## 3. Como usar

No nó de login, com `run/setenv-gnu.bash` e `module load cray-python`. `E=$COUPLER_ROOT/tools/benchmark/escala-mpas`.

```bash
# 1a. dados do GFS no formato do WPS, se não houver <prefixo>:<data> na Jaci
python3 $E/gera_gfs_wps.py gera --ref-init $BENCH/rep1/C0/x1.40962.init.nc \
    --grib gfs.t00z.pgrb2.0p25.f000 --wps DIR_DO_WPS --dest $REF/gfs-wps

# 1b. condição inicial de 60 km, com as opções lidas no init.nc de 120 km
python3 $E/gera_init_malha.py init --ref-init $BENCH/rep1/C0/x1.40962.init.nc \
    --entrada x1.163842.static.nc --graph x1.163842.graph.info \
    --modelo $COUPLER_ROOT/models/atmos/MONAN-Model --met $REF/gfs-wps --dest $REF/ic-60km
qsub $REF/ic-60km/init.pbs
python3 $E/gera_init_malha.py confere --ref-init $BENCH/rep1/C0/x1.40962.init.nc \
    --entrada $REF/ic-60km/x1.163842.init.nc

# 2. diretórios p0128 a p1024, com rep1 a rep3
python3 $E/prepara_escala.py --base $BENCH/rep1/C0 --init $REF/ic-60km/x1.163842.init.nc \
    --graph x1.163842.graph.info --exe $EXE_C0 --dest $REF/escala-60km

# 3. piloto e, depois, as demais rodadas
cd $REF/escala-60km/p0512/rep1 && bash $B/roda-c0-mpas.sh --npes 512

# 4. tabelas: escala.md e escala.json
python3 $E/extrai_escala.py $REF/escala-60km
```

Sem `x1.163842.static.nc`, a etapa `static` do `gera_init_malha.py` o cria a partir do `x1.163842.grid.nc` e dos dados do `WPS_GEOG`, com um só processo.

## 4. Arquivos

| Arquivo | Papel |
| --- | --- |
| `gera_gfs_wps.py` | roda o `ungrib.exe` do WPS na análise do GFS, com o prefixo e a data do `init.nc` de referência, e confere campos, data e níveis |
| `gera_init_malha.py` | monta a geração do `static.nc` e do `init.nc`, e confere o resultado contra a referência |
| `prepara_escala.py` | monta um diretório por número de PETs e repetição, com as partições METIS |
| `extrai_escala.py` | aceleração, eficiência, comparação com a hipótese e janela de 2 horas refeita |
| `mpas_arquivos.py` | leitura e edição de namelist, streams e cabeçalho NetCDF |
| `../custo-base/roda-c0-mpas.sh` | submete e espera; a opção `--ppn` (padrão 128) define os ranks por nó |

## 5. Suposições a conferir na Jaci

| Id | Suposição | Como se confere |
| --- | --- | --- |
| E1 | o `init.nc` de 120 km traz as opções `config_*` nos atributos globais | **confirmada** em 01/01/2027: prefixo `GFS`, 2026-03-29_00:00:00 |
| E2 | a análise do GFS de 0,25° serve no lugar da usada a 120 km, cuja resolução não se sabe | etapa `confere`; para o tempo de execução, a diferença deve ser desprezível |
| E3 | um `static.nc` em precisão simples, como o distribuído pelo NCAR, serve ao executável em precisão dupla e tem os campos de que o MONAN-A precisa | etapa `confere`: nenhuma variável ausente |
| E4 | o passo de 300 s é estável | piloto termina, com 288 passos |
| E5 | 128 ranks por nó, como no C0 de 120 km | `#PBS -l select` do `c0-mpas.pbs` |

## 6. Sistema acoplado (C1) com a atmosfera a 60 km

Mede o custo do cap da atmosfera com mais PETs, que a estimativa da janela de 2 horas supõe crescer na mesma proporção que eles (7,5 s × PETs ÷ 128 por dia simulado). O oceano e o gelo ficam na grade atual. **Ainda não rodado na Jaci**; os scripts foram testados com arquivos fictícios (`tests/scripts/confere-escala-acoplado.bash`).

```bash
# diretórios p0128 a p1024, com rep1 a rep3; a base é um acoplado de 120 km limpo
python3 $E/prepara_acoplado.py --base $REF/exp/bench164-base \
    --init $REF/malha-60km/ic/x1.163842.init.nc --graph $REF/malha-60km/x1.163842.graph.info \
    --c0 $REF/escala-60km --dest $REF/acoplado-60km

# piloto: 512 + 36 + 4 PETs, com os mesmos 128 ranks por nó do C0
cd $REF/acoplado-60km/p0512/rep1/C1 && bash $B/roda-c1-perfil.sh -n 552 --ppn-atm 128

# tabelas: acoplado.md e acoplado.json
python3 $E/extrai_acoplado.py $REF/acoplado-60km --c0 $REF/escala-60km
```

Três pontos do acoplador condicionam o preparo:

| Ponto | Consequência |
| --- | --- |
| `mesh_filename_for_bootstrap` (`src/caps/atmos/mpas_atm_setup.F90`) procura `config_input_name`, que não existe no namelist do MONAN-A, e abre sempre `x1.40962.init.nc` | cada C1 tem um link com esse nome para o `init.nc` de 60 km. Não use esse link em outro experimento |
| `cpl_regdecomp` (`src/coupling/cpl_grids.F90`) divide as grades do mediador por todos os PETs | o total precisa de fatores pequenos. 512 + 32 + 4 = 548 = 4 × 137 não serve; com 36 + 4, os quatro totais (168, 296, 552 e 1064) servem. O script recusa os que não servem |
| `run_esmApp.jaci` põe até 256 ranks por nó | `--ppn-atm 128` repete a ocupação do C0 |

O cap é o Run da atmosfera no PET 0 menos o trabalho do MPAS na mesma rodada. Por isso, não inclui a espera pelo oceano, que entra só no tempo total.
