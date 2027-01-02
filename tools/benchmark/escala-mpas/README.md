# Escalabilidade do MONAN-A sozinho (C0) numa malha mais fina

INPE / CGCT / DIMNT, Grupo de Trabalho para Acoplamento de Modelos.

## 1. Para que serve

Mede quanto tempo o MONAN-A sozinho leva para simular um dia na malha de 60 km (`x1.163842`, 163 842 células), com 128, 256, 512 e 1024 PETs. O resultado confirma ou corrige a parcela da atmosfera na estimativa da janela de 2 horas (`../custo-base/README.md`, seção 10.4), que supunha, até 01/01/2027, escalabilidade ideal: 572 s por dia simulado com 128 PETs, divididos pelo número de vezes que se multiplicam os PETs.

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
| `prepara_acoplado.py`, `extrai_acoplado.py` | o mesmo para o sistema acoplado (seção 6); `--troca` muda a grade de troca |
| `compara_troca.py` | compara os campos de duas rodadas com grades de troca diferentes (seção 6.3) |
| `mede_rota_oceano.py` | mede, nos diagnósticos já gravados, o que a rota `atm2ocn` perde por usar um só ponto por célula do oceano (seção 6.3) |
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

Mede o custo do cap da atmosfera com mais PETs, que a estimativa da janela de 2 horas supõe crescer na mesma proporção que eles (7,5 s × PETs ÷ 128 por dia simulado). O oceano e o gelo ficam na grade atual. Rodado na Jaci em 01/01/2027: cap de 9,5, 15,2 e 26,9 s com 128, 256 e 512 PETs (3 rodadas cada) e de 49,5 s com 1024 (3 rodadas, rede no modo `hybrid`). Com a exportação atual, o cap custa de 4,0 a 5,0 s (seção 6.2). Conferência local em `tests/scripts/confere-escala-acoplado.bash`.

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

### 6.1 Falha da rede com 1064 PETs

Duas das três primeiras rodadas com 1024 + 36 + 4 PETs abortaram (sinal 6) na primeira troca:

```
cxip_ux_onload_cb() ... [Fatal] LE resources not recovered during flow control.
FI_CXI_RX_MATCH_MODE=[hybrid|software] is required
```

Não é falta de memória, apesar da dica do `run_esmApp.jaci`. As placas da rede têm um número limitado de entradas (LE) para receber mensagens, e ele se esgotou enquanto o mediador calculava os pesos da rota `ocn2atm_landmask` (`ESMF_FieldRegridStore`). No modo `hybrid`, a recepção passa a ser feita por software quando as entradas acabam. O `run_esmApp.jaci` agora escolhe esse modo sozinho acima de 552 PETs, e o `roda-c1-perfil.sh` anota no `benchmark.info` o que foi usado. As rodadas abaixo são anteriores a isso e exportavam a variável, o que ainda funciona e tem precedência:

```bash
python3 $E/prepara_acoplado.py ... --pets 1024 --dest $REF/acoplado-60km-hybrid
cd $REF/acoplado-60km-hybrid/p1024/rep1/C1
FI_CXI_RX_MATCH_MODE=hybrid bash $B/roda-c1-perfil.sh -n 1064 --ppn-atm 128

# o ponto de 1024 do segundo diretório substitui o do primeiro
python3 $E/extrai_acoplado.py $REF/acoplado-60km $REF/acoplado-60km-hybrid --c0 $REF/escala-60km
```

Com o modo `hybrid`, as 12 rodadas de 1024 PETs feitas até 02/01/2027 terminaram sem a falha. Como ela é intermitente, isso não prova que nunca volte. O limite de 552 é o maior total que completou rodadas no modo padrão; entre 553 e 1063 PETs nada foi medido, e o script fica do lado seguro. Até 552, o `.pbs` não muda.

### 6.2 Exportação com envio só das caixas com células

Na exportação anterior, cada PET enviava ao PET 0 a grade de 360 × 180 inteira, duas vezes por campo. Agora envia só as caixas que têm células suas (`ordered_sum_to_root`, `src/caps/atmos/mpas_cell_binning.F90`), e o PET 0 as soma na mesma ordem de PETs.

Validação na Jaci (01/01/2027): PASS, 73 arquivos iguais e nenhum diferente, a 120 km com 164 PETs (job 937935, contra a `BENCH164-REF`) e a 60 km com 512 + 36 + 4 PETs (job 937937, contra a `ACOP60-P0512`, criada com a versão anterior).

Tempos a 60 km, em segundos por dia simulado, antes → agora, média de três rodadas de cada:

| PETs da atmosfera | Exportação | Importação | Cap | Run da atmosfera | Total | C1 − C0 |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 128 | 5,8 → 0,3 | 1,7 → 1,7 | 9,5 → 4,0 | 518,9 → 513,6 | 554,9 → 550,0 | 37,5 → 32,6 |
| 256 | 11,5 → 0,4 | 1,8 → 1,8 | 15,2 → 4,2 | 262,5 → 251,6 | 299,3 → 287,7 | 44,7 → 33,2 |
| 512 | 22,7 → 0,4 | 2,3 → 2,0 | 26,9 → 4,3 | 148,0 → 125,6 | 186,4 → 162,0 | 59,2 → 34,8 |
| 1024 | 44,6 → 0,4 | 2,9 → 2,6 | 49,5 → 5,0 | 112,5 → 67,3 | 152,9 → 111,6 | 84,7 → 43,3 |

- **O cap quase não cresce mais com os PETs.** A reta passa de 3,8 + 5,72 × (PETs ÷ 128) para 3,8 + 0,14 × (PETs ÷ 128). Com 1024 PETs, ele cai de 44 % para 7 % do Run da atmosfera.
- **Com 1024 PETs, o oceano passa a ser o mais lento** (74,4 s em 36 PETs, contra 67,3 s da atmosfera). O total e C1 − C0 desse ponto incluem a espera por ele.
- **A importação é agora a maior das duas etapas de troca** (1,7 a 2,6 s).

As rodadas novas estão em `$REF/acoplado-60km-export`. Extraia os dois destinos separadamente: no mesmo `extrai_acoplado.py`, as rodadas novas substituiriam as antigas na tabela.

### 6.3 Grade de troca de 0,5°

A 60 km, cada caixa de 1° faz a média de cerca de 2,5 células. Com `exchange_res_deg = 0.5` (`&nuopc_atm`), a grade de troca passa a 720 × 360.

Na Jaci (01/01/2027), a validação de 1° deu PASS, com 73 arquivos iguais, a 120 km (job 938082, contra a `BENCH164-REF`) e a 60 km (job 938084, contra a `ACOP60-P0512`). Resultados de 0,5° com 36 PETs no oceano e 4 no gelo, **média de três rodadas** (1024 no modo `hybrid`); segundos por dia simulado:

| PETs da atmosfera | Grade | Cap | Importação | Exportação | Mediador | Transferência | Inicialização | Total | C1 − C0 |
| ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 512 | 1° | 4,3 | 2,0 | 0,4 | 3,0 | 0,22 | 33,4 | 162,0 | 34,8 |
| 512 | 0,5° | 8,1 | 3,1 | 3,1 | 8,3 | 0,37 | 36,2 | 173,9 | 46,6 |
| 512 | 0,5°, conservativa (2 rodadas) | 7,8 | 2,7 | 3,1 | 8,0 | 0,27 | 36,0 | 173,0 | 45,7 |
| 1024 | 1° | 5,0 | 2,6 | 0,4 | 3,2 | 1,13 | 33,7 | 111,6 | 43,3 |
| 1024 | 0,5° | 8,8 | 3,6 | 3,2 | 8,7 | 1,09 | 38,0 | 121,4 | 53,2 |
| 1024 | 0,5°, conservativa | 8,7 | 3,5 | 3,2 | 8,8 | 1,60 | 38,9 | 122,1 | 53,8 |

A janela de 2 horas não muda (39 dias com 512 PETs e 74 com 1024; 27 e 51 com margem de 30 %), porque quem limita a conta é o oceano na resolução final, que é estimado. A conta supõe 11 s por dia para o mediador; em 0,5°, ele já leva 8,3 a 8,7 s com o oceano atual, e um oceano maior pode passar dos 11 s.

Preenchimento das caixas sem célula, medido fora da Jaci com uma malha icosaédrica de 163 842 pontos e um campo analítico (RMS do erro nas caixas vazias, na unidade do campo, cuja amplitude é de cerca de 25):

| Grade de troca | Caixas vazias | Por passadas (`fill_empty_bins`) | Caixa mais próxima (`mpas_nearest_fill.F90`) |
| --- | ---: | ---: | ---: |
| 1° | 6 688 (10 %) | 1,33 (em uso) | 0,29 |
| 0,5° | 101 218 (39 %) | 0,94 | 0,23 (em uso) |
| 0,25° | 872 958 (84 %) | 1,25 | 0,39 (em uso) |

Em 1°, o método antigo foi mantido para não mudar os resultados. O novo leva cerca de 5 ms por campo em 0,5°, só no PET 0.

```bash
# 1°: PASS a 120 km contra a BENCH164-REF e a 60 km contra a ACOP60-P0512; depois:
python3 $E/prepara_acoplado.py ... --pets 512 1024 --troca 0.5 --dest $REF/acoplado-60km-troca05
cd $REF/acoplado-60km-troca05/p0512/rep1/C1 && bash $B/roda-c1-perfil.sh -n 552 --ppn-atm 128
# campos: a rodada de 1° é a referência
python3 $E/compara_troca.py $REF/acoplado-60km-export/p0512/rep1/C1 $REF/acoplado-60km-troca05/p0512/rep1/C1
```

Três cuidados na leitura dos resultados:

- **Fluxos para o oceano.** A rota `atm2ocn` leva a cada célula do oceano o valor de um só ponto da grade de troca (vizinho mais próximo). O `mom6_import` é gravado antes dessa rota e não mostra a perda. Ver a média conservativa, abaixo.
- **Preenchimento por vizinhança no mediador.** As passadas das rotas (`max_iter`) contam caixas, e não graus: em 0,5°, alcançam metade da distância.
- **Custo.** O mediador reúne os campos em todos os PETs, e o volume fica 4 vezes maior em 0,5°. Os tempos estão na tabela acima.

#### Média conservativa na rota `atm2ocn`

Diferença entre o ponto que a rota usa e a média na área de cada célula do oceano, medida na Jaci com o `mede_rota_oceano.py` (24 horários; RMS dividido pelo desvio padrão espacial):

| Campo | 1° | 0,5° |
| --- | ---: | ---: |
| Chuva (`Faxa_rain`) | 71 % | 119 % |
| Calor sensível (`Foxx_sen`) | 29 % | 28 % |
| Onda longa (`Foxx_lwnet`) | 22 % | 22 % |
| Evaporação (`Foxx_evap`) | 17 % | 18 % |
| Tensão zonal do vento (`Foxx_taux`) | 18 % | 18 % |
| TSM (`So_t`) | 2,4 % | 2,3 % |

Refinar a grade de troca, sozinho, não melhora o que o oceano recebe. A opção `--conservativo` do `prepara_acoplado.py` passa a rota para `conserve,nearest_stod` em `&nuopc_regrid`, sem recompilar. Uma rodada em 0,5° com 512 PETs (job 938101), contra a rep1 com o vizinho mais próximo: total de 173,3 s (173,9 na média de três), energia cinética do oceano 0,10 % menor depois de 24 horas, massa, sal e temperatura médios iguais nos dígitos impressos, e TSM entregue à atmosfera com RMS de 0,31 K no primeiro horário.

**Costa.** O mediador zera os fluxos nas caixas de terra antes da rota, que não usa máscara. Com a média na área, esses zeros entrariam nas células costeiras, e o fluxo delas cairia na proporção da terra: um erro sistemático, e não de amostragem. Foi o que aconteceu na rodada do job 938101. Em 0,5°, as caixas de terra somam 0,35 % da área das células de mar, concentradas na costa. O `mede_rota_oceano.py` mede a perda. O mediador agora a corrige (`average_fluxes_over_sea`, em `med_export.F90`): divide cada um desses fluxos pela parte de mar da célula, e o oceano recebe a média só das caixas de mar. Com o vizinho mais próximo, a parte de mar é 0 ou 1 e nada muda.

Perda que a correção evita, calculada pelo `mede_rota_oceano.py` com os campos da grade de troca da própria rodada (24 horários, 0,5°); não é a diferença entre duas rodadas. São 902 das 19 303 células de mar (4,7 %), com parte de terra de 8,8 % na mediana, 20,8 % no percentil 90 e 67,7 % no máximo:

| Fluxo [W/m²] | Média na costa | Perda na costa | Perda na média de todo o mar |
| --- | ---: | ---: | ---: |
| Onda curta | 176,5 | 21,5 | 0,66 |
| Calor líquido | 15,4 | 3,1 | 0,09 |

Em um dia, o efeito no estado é pequeno: com e sem a correção, a TSM entregue à atmosfera tem RMS de 0,05 K e viés perto de zero. Uma rodada de um dia não mostra o efeito acumulado.

**Validação na Jaci (01/01/2027, commit `dd65a9b`).** Em 1° a 60 km, com 512 PETs na atmosfera: PASS contra a `ACOP60-P0512`, 73 arquivos iguais. Em 0,5° com a rota conservativa: linha de base nova, **`ACOP60-T05C-P0512`** (512 + 36 + 4 PETs), e a repetição deu PASS, 73 arquivos iguais. É a configuração adotada para as rodadas a 60 km. Com 1024 PETs (três rodadas em 02/01/2027, modo `hybrid`), o total é de 122,1 s por dia, contra 121,4 com o vizinho mais próximo; a diferença é de 0,6 %, e a maior parte está na inicialização (38,9 contra 38,0 s). Essas rodadas não têm linha de base própria.

A rota também leva So_t, Sx_tsfc, a máscara, a rugosidade e os fluxos do gelo: trocar o método muda o oceano, o gelo e a atmosfera. O padrão do acoplador não muda (1°, vizinho mais próximo).

```bash
python3 $E/prepara_acoplado.py ... --pets 512 --troca 0.5 --conservativo --dest DEST
# conferência de uma mudança que não deve alterar resultados, no diretório C1 da rodada:
bash $COUPLER_ROOT/tools/dev/compara-linha-base.bash -l ACOP60-T05C-P0512 -o $REF/baseline
```

### 6.4 Vegetação sintética a 60 km

**Com a troca agrupada no cap (02/01/2027), resultado principal.** O cap passou a levar os campos de cada sentido numa só mensagem (`src/caps/atmos/mpas_grid_exchange.F90`). Validação na Jaci: PASS, 73 arquivos iguais, a 120 km em 1° contra a `BENCH164-REF` e a 60 km em 0,5°, com 6 campos de vegetação em cada sentido, contra a `ACOP60-T05C-P0512`.

Com 512 PETs na atmosfera e troca em 0,5° conservativa, em segundos por dia simulado, sem o cálculo da vegetação:

| 6 campos em cada sentido | Cap, antes → agora | Conectores, agora | Total no acoplador, antes → agora | Em relação a C0, antes → agora | Rodadas, antes e agora |
| --- | ---: | ---: | ---: | ---: | ---: |
| troca a cada 3600 s | 2,1 → **0,26** | 0,15 | 2,3 → **0,4** | 1,8 % → 0,3 % | 2 e 1 |
| troca a cada 300 s | 25,6 → **2,9** | 0,7 e 2,6 | 29,5 → **4,5** (3,6 e 5,5) | 23 % → 3,6 % | 2 e 2 |

Sistema sem vegetação, com todos os componentes trocando a cada 300 s e sem diagnósticos (`c1-300`):

| | Antes (2 rodadas) | Agora (1 rodada) |
| --- | ---: | ---: |
| Cap da atmosfera | 52,5 | 10,0 |
| Run da atmosfera | 175 | 133 |
| Run do oceano | 135 | 136 |
| Tempo total | 249,5 | 220,5 |

1. **O cap da vegetação custa quase 9 vezes menos,** um pouco melhor que as 6 vezes do protótipo (`../custo-campo/README.md`). O número estável é o do cap; os conectores variam entre rodadas, porque incluem a espera de alguns PETs.
2. **Os campos do oceano também ganham.** A cada 300 s, o total sem vegetação cai 29 s, ou 12 %.
3. **O C2 − C1 a cada 300 s deixa de medir a vegetação** (+0,8 e +9,2 s). Atmosfera e oceano quase empatam, e a espera esconde o custo. Na rodada de +9,2 s, o mediador também demorou 4 s a mais, o que indica variação entre rodadas.
4. **A troca frequente do sistema inteiro continua a pesar.** A cada 300 s, o total é cerca de 50 s maior que de hora em hora (220,5 contra cerca de 170). O cap explica só uma parte pequena: o oceano vai de 71 para 136 s, e o mediador, de 8 para 24 s.
5. **Não medido com a troca agrupada:** 20 campos, e C1 de hora em hora com 512 PETs.

Com 1024 PETs (02/01/2027, modo `hybrid`, 6 campos em cada sentido). A rodada de hora em hora com vegetação é igual, bit a bit, à da seção 6.3 sem vegetação e com o cap anterior (73 arquivos, `nccmp`). O cap anterior não foi medido a cada 300 s nesse ponto; o valor com ≈ é uma conta por proporção:

| 6 campos em cada sentido | Cap, antes → agora | Conectores, agora | Total no acoplador, antes → agora | Em relação a C0, antes → agora | Rodadas, antes e agora |
| --- | ---: | ---: | ---: | ---: | ---: |
| troca a cada 3600 s | 2,5 → **0,67** | 0,55 | 3,0 → **1,2** | 4,4 % → 1,8 % | 1 e 1 |
| troca a cada 300 s | ≈ 30 → **8,5** (7,9 e 9,2) | 5,7 e 5,4 | ≈ 36 → **14,1** (13,6 e 14,6) | ≈ 53 % → 21 % | 0 e 2 |

| Sistema sem vegetação, 1024 PETs, 1 rodada de cada | De hora em hora | A cada 300 s, sem diagnósticos |
| --- | ---: | ---: |
| Cap da atmosfera | 4,7 (era 8,7) | 16,0 |
| Run da atmosfera | 67,3 | 80,6 |
| Run do oceano | 71,4 | 142,0 |
| Mediador | 8,7 | 23,8 |
| Tempo total | 118,2 (era 122,1) | 207,6 |

1. **O custo da troca cresce com os PETs.** De 512 para 1024, a troca da vegetação a cada 300 s vai de 4,5 para 14,1 s, enquanto a atmosfera sozinha cai de 127 para 68 s. A proporção sobe de 3,6 % para 21 %.
2. **Cerca de 40 % desse custo está nos conectores,** que a troca agrupada não muda. Quase tudo é na volta (`VEG -> MPAS`): 18 a 20 ms por troca nas três rodadas, contra 2 a 6 ms com 512 PETs. A causa não foi investigada.
3. **O C2 − C1 não mede a vegetação** (+1,9 s de hora em hora; −1,1 e −0,4 s a cada 300 s). O oceano, com 36 PETs, é o mais lento, e a espera por ele esconde a troca. Com um oceano mais rápido, ela apareceria.
4. **Trocar tudo a cada 300 s custa cerca de 89 s a mais por dia,** sobretudo pelo oceano, que dobra de tempo.

Diretórios em `$REF/veg-60km-agrupada`: `v6`, `c1-300` e `v6-300`, e os mesmos nomes com `-1024`, mais `c1-1024`, montados como os da matriz abaixo.

**Com o cap anterior.**

Medido na Jaci em 02/01/2027: o C2 (`../custo-base/README.md`, seção 9) com a atmosfera a 60 km e a troca em 0,5° conservativa. Com 6 campos em cada sentido e troca de hora em hora: PASS contra a `ACOP60-T05C-P0512`, 73 arquivos iguais. Segundos por dia simulado, sem o cálculo da vegetação; C0 é a atmosfera sozinha com os mesmos PETs:

| PETs da atmosfera | Campos | Troca | Cap | Conectores | Total no acoplador | Em relação a C0 | C2 − C1 no tempo total | Rodadas |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 512 | 6 + 6 | 3600 s | 2,1 | 0,1 | **2,3** | 1,8 % | +3,1 e +3,7 | 2 |
| 512 | 20 + 20 | 3600 s | 7,2 | 0,2 | 7,3 | 5,7 % | +8,4 | 1 |
| 512 | 6 + 6 | 300 s | 25,6 | 1,3 e 6,4 | **29,5** (26,8 e 32,2) | 23 % | +19,3 e +33,3 | 2 |
| 1024 | 6 + 6 | 3600 s | 2,5 | 0,5 | 3,0 | 4,4 % | +0,8 | 1 |

Totais de C1: 173,0 s (512, 3600 s), 249,5 s (512, 300 s, sem diagnósticos; 248,4 e 250,5) e 122,1 s (1024, 3600 s).

1. **A estimativa ficou um pouco abaixo da medida.** Ela previa até 2 s de hora em hora e até 25 s a cada passo da atmosfera. O cap a confirma (2,1 e 25,6 s); os conectores levam os totais a 2,3 e 29,5 s.
2. **Por campo e troca:** 0,0097 s na exportação e 0,0053 s na importação, sem parte fixa (três pontos, R² de 1,0000). A 120 km, com 128 PETs e troca em 1°, eram 0,0010 e 0,0004 s. Mudaram juntos a grade de troca, com 4 vezes mais pontos, o método de preenchimento e os PETs; o teste de `../custo-campo/README.md` separou as causas, e a principal era a grade.
3. **A cada 300 s, as duas rodadas diferem em 14 s no total** (268,7 e 282,8 s), e só 5 s estão nos conectores da vegetação. O C2 − C1 dessa linha é, por isso, pouco preciso; o cap variou só 0,3 s.
4. **Com 1024 PETs, o C2 − C1 não mede a vegetação:** atmosfera e oceano empatam (74,5 e 73,6 s), e a espera esconde quase todo o custo. A troca a cada 300 s não foi medida nesse ponto; por proporção, seriam cerca de 36 s por dia, metade da atmosfera sozinha.
5. **A rodada de 1064 PETs usou o modo `hybrid` escolhido pelo `run_esmApp.jaci`,** sem a variável exportada, e terminou normalmente.

Matriz e preparo:

O `prepara_acoplado.py` ganhou três opções: `--veg IDA:VOLTA:CARGA`, `--dt-coupling S` e `--sem-diag`, que desliga os arquivos de diagnóstico do acoplador.

| Diretório | PETs da atmosfera | Campos | Troca | Diagnósticos | Rodadas | Serve para |
| --- | ---: | ---: | ---: | --- | ---: | --- |
| `v6` | 512 | 6 + 6 | 3600 s | ligados | 2 | custo de hora em hora e PASS contra a `ACOP60-T05C-P0512` |
| `v20` | 512 | 20 + 20 | 3600 s | ligados | 1 | custo por campo |
| `c1-300` | 512 | nenhum | 300 s | desligados | 2 | referência sem vegetação |
| `v6-300` | 512 | 6 + 6 | 300 s | desligados | 2 | custo a cada passo da atmosfera |
| `v6-1024` | 1024 | 6 + 6 | 3600 s | ligados | 1 | efeito dos PETs |

As referências a cada 3600 s são as rodadas da seção 6.3. Com troca a cada 300 s, os diagnósticos dariam 288 arquivos de cada tipo, e a gravação esconderia o custo da troca; por isso ficaram desligados nos dois lados da comparação. Extraia 512 e 1024 PETs em separado: o `extrai_custo_veg.py` ajusta a reta por `dt_coupling` e não distingue os PETs.
