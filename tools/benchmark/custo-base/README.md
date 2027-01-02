# Benchmark do acoplamento: custo base (C0 e C1) e vegetação sintética (C2)

INPE / CGCT / DIMNT, Grupo de Trabalho para Acoplamento de Modelos.
MONAN-A 2.0 (MPAS 8.3.1) com MOM6 e SIS2, NUOPC/ESMF 8.9.1.

Versão 0.6 (25/12/2026), resultados de 26/12/2026, C2 repetido e texto revisto em 01/01/2027, com a exportação otimizada do cap (seção 9.5). O que os resultados indicam para a vegetação está na seção 11. Os testes foram repetidos na Jaci com 164 PETs (128 + 32 + 4), divisão que equilibra a atmosfera e o oceano: são os resultados principais (seções 2.1 e 9.5). Os de 152 PETs (128 + 20 + 4) ficam como referência (seções 2.2 e 9.5). A 0.6 acrescenta o experimento C2, com um componente sintético de vegetação (seção 9), e as etapas do cap da atmosfera (seção 6 do relatório). A 0.5 mede o cap da atmosfera no PET 0, compara C1 com o `total time` do MPAS em C0 (sem o lançamento do `mpiexec`), usa caminhos absolutos e copia, em vez de ligar, os arquivos que o MOM6 regrava. A 0.4 separa, em cada conector, a transferência da espera embutida (seção 5.2). A 0.3 acrescenta ao relatório o custo computacional de cada componente (Run × PETs). A 0.2 acrescenta as regiões de tempo do mediador (seção 5). As suposições que precisam ser conferidas na primeira execução estão marcadas como **S1** a **S10** (seção 6).

## 1. Para que serve

Antes de medir quanto custaria acrescentar um modelo de dinâmica de vegetação ao MONAN-Coupler, é preciso saber quanto custa o acoplamento que já existe. Este conjunto de scripts mede esse custo base com dois experimentos:

| Experimento | O que roda | PETs | Pergunta |
| --- | --- | --- | --- |
| **C0** | MONAN-A sozinho (`atmosphere_model` autônomo, sem acoplador) | 128 | quanto custa a atmosfera sem nenhum acoplamento? |
| **C1** | sistema acoplado MONAN-A + MOM6 + SIS2, concorrente, `split` | 128 + 32 + 4 = 164 (referência: 128 + 20 + 4 = 152) | quanto custa o mesmo período com o acoplamento? |

A atmosfera tem o mesmo número de PETs nos dois (128). Assim a diferença entre eles não vem de outra decomposição da malha do MPAS, e sim do acoplamento: cap da atmosfera, mediador, conectores e espera pelo componente mais lento em tempo de execução (*wall-clock time*), quando há um.

Os números de C1 servem depois de referência para o experimento com vegetação (C2), seja ela um componente novo do acoplador, seja ela parte do núcleo do MONAN-A.

## 2. O que se mede e de onde vem

```
 C1, um passo de acoplamento (concorrente, 3600 s simulados)
 ─────────────────────────────────────────────────────────────────────►  tempo
 PET 0..127   │MED→MPAS│ MPAS: passos de config_dt + cap (binning 1°) │ ..espera... │MPAS→MED│ MED │
 PET 128..159 │MED→OCN │ OCN (MOM6)                                         │OCN→MED │ MED │
 PET 160..163 │MED→ICE │ ICE (SIS2) │ ......... espera .....................│ICE→MED │ MED │
              └─conectores─┘                                              └conectores┘ mediador
                                                    (o MED roda em todos os 164 PETs)

 C0, o mesmo período
 PET 0..127   │ MPAS: passos de config_dt │ MPAS: idem │ ...
```

| Grandeza | Fonte | Ferramenta |
| --- | --- | --- |
| tempo de cada fase de componente e de conector, por PET e resumido | `ESMF_Profile.summary` (resumo) e tabela `Region Timings` no fim de cada `logs/PET*.esmApp.log` (por PET), com `ESMF_RUNTIME_PROFILE=ON` e saída `TEXT SUMMARY` | `extrai_custo_base.py` |
| tempo de cálculo por componente, tempo parado e gargalo | `logs/PET*.esmApp.log` (pares `intro`/`extro`) | `tools/coupler/analisa_balanceamento_pets.py`, chamado pelo extrator |
| campos de cada conector | relatório dos conectores no log do PET 0 (`conector MPAS -> MED: N campo(s)`, de `cpl_check.F90`) | `extrai_custo_base.py` |
| tempo de integração do MPAS em C0 e em C1, e número de passos | linhas `Begin timestep` e `Timing for integration step` do log do MPAS do PET 0, `log.atmosphere.0000*.out` (C0: `log.atmosphere.0000.out`; C1: na V1 de 24/12/2026, `"log.atmosphere.0000.d****.out"`, com asteriscos literais). O acoplado não imprime a tabela de timers; `Timing for integration step` mede o mesmo intervalo do timer `time integration` (em volta de `atm_do_timestep`, `mpas_atm_core.F`) | `extrai_custo_base.py` |
| tempo de execução de C0 | `logs/c0_run.log` (linha `BENCH C0 ... parede_mpiexec_s=`) | `roda-c0-mpas.sh` |

A decomposição que o extrator calcula:

| Custo | Conta | Comentário |
| --- | --- | --- |
| sobrecusto total do acoplamento | região `[ESMF]` de C1 − `total time` do MPAS em C0 | as duas sem o lançamento do `mpiexec`, que só C0 mede; inclui a inicialização do MOM6 e do SIS2 e a espera pelo componente mais lento em tempo de execução (pequena com 164 PETs, 30 s com 152) |
| custo computacional de cada componente | Run × PETs (PET·s) | mostra qual componente consome mais máquina (hoje, a atmosfera); não é o mesmo que o mais lento |
| cap da atmosfera | Run do MPAS no PET 0 em C1 − trabalho do MPAS em C1 (integração + diagnóstico + saída, somas das linhas `Timing for ...` do log do PET 0) | binning para a grade de 1°, `inject_ocean_cells`, cópia de estados; as duas parcelas vêm do mesmo PET e da mesma rodada |
| mediador | Run do MED em C1 | fluxos bulk NCAR, regrid interno, extrapolação |
| cada conector | transferência: tempo do `<A>-TO-<B>` nos PETs da origem A; espera: máximo entre PETs − transferência | redistribuição e interpolação entre blocos de PETs; a espera é desbalanceamento (seção 5.2) |
| por troca | custo ÷ número de chamadas | com `dt_coupling = 3600`, 24 trocas por dia |
| por campo (estimado) | transferência do conector por troca ÷ número de campos | acréscimo no caminho crítico, com as tabelas por PET (seção 5.2); S6 |

**Exemplo de leitura.** Se a atmosfera em C1 tiver 82,7 s de Run no PET 0 e o log do MPAS somar 75,1 s de integração, diagnóstico e saída, o cap da atmosfera custa 82,7 − 75,1 = 7,6 s em 24 trocas, ou cerca de 0,3 s por troca (números da rep1 de 24/12/2026, com 152 PETs). O custo por campo e por troca dos conectores e das interpolações é o que permite estimar, depois, quanto custariam os campos que a vegetação traria (LAI, fração de vegetação, albedo, rugosidade, fluxos de carbono).

**Maior custo computacional não é o mesmo que mais lento.** Com 128 + 32 + 4 PETs, a atmosfera e o oceano levam quase o mesmo tempo de Run, 82,2 e 82,8 s; o gelo, 6 s. Mesmo assim, a atmosfera tem, de longe, o maior custo computacional: 82,2 s × 128 PETs ≈ 10 500 PET·s, contra 82,8 s × 32 PETs ≈ 2 650 PET·s do oceano. Com 128 + 20 + 4 PETs, a diferença entre as duas medidas era mais visível: o oceano, com custo cerca de cinco vezes menor, levava 113 s, e a atmosfera (83 s) esperava por ele cerca de 30 s no dia. Essa espera, e não o custo do oceano, era o que ele acrescentava a C1 − C0. O relatório do extrator mostra as duas grandezas: o componente mais lento em tempo de execução e o de maior custo computacional, em PET·s.

### 2.1 Resultados na Jaci com 164 PETs (26/12/2026)

Resultado principal do benchmark: 128 PETs para a atmosfera, 32 para o oceano e 4 para o gelo. Com essa divisão, a atmosfera e o oceano levam quase o mesmo tempo (82,2 e 82,8 s), e a espera entre eles quase desaparece. Os resultados anteriores, com 152 PETs, estão na seção 2.2, como referência. Todos valem para as grades testadas; o efeito de aumentar a resolução está na seção 10.

Extrator v0.6, 1 dia simulado (2026-03-29), 144 passos de 600 s do MPAS, binário da `develop` em `a9e0668`. A rodada piloto passou na comparação bit a bit com a linha de base `BENCH164-REF`, criada para esse total de PETs. Média de três repetições, com a amplitude entre parênteses, em segundos:

| Grandeza | Valor (s) |
| --- | ---: |
| C0: `total time` do MPAS | 77,18 (0,12) |
| C1: região `[ESMF]` | 120,48 (0,99) |
| C1 − C0 (+56 %) | 43,29 (0,90) |
| Run da atmosfera (MPAS) | 82,25 (0,21) |
| Run do oceano (MOM6) | 82,82 (2,16) |
| espera pelo oceano (Run OCN − Run MPAS) | 0,6 |
| inicialização a mais (estimativa por diferença) | ≈ 32,4 |
| cap da atmosfera | 7,46 (0,16) |
| mediador | 2,74 (0,03) |
| transferência nos conectores | 0,13 (0,01) |

Frequência de troca (uma rodada de cada, C0 da rep1):

| `dt_coupling` | C1 (s) | C1 − C0 (s) | Cap (s) | Mediador (s) | Run MPAS (s) | Run OCN (s) |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 3600 (média) | 120,5 | 43,3 | 7,5 | 2,7 | 82,2 | 82,8 |
| 1800 | 128,0 | 50,7 | 14,5 | 4,9 | 89,2 | 81,9 |
| 600 | 176,7 | 99,5 | 42,9 | 13,6 | 117,7 | 124,3 |
| 600, sem diagnósticos | 165,8 | 88,5 | 37,6 | 3,7 | 113,2 | 124,5 |

Como ler:

- **A inicialização é a maior parcela de C1 − C0.** São cerca de três quartos do sobrecusto de uma rodada de 1 dia, pagos uma vez por rodada. Numa rodada de vários dias, o seu peso diminui.
- **O MOM6 e o SIS2 não têm parcela própria em C1 − C0.** Eles rodam ao mesmo tempo que a atmosfera, em outros PETs, e tempos simultâneos não se somam. Dos 82,8 s do MOM6, só alongam a rodada os 0,6 s que passam dos 82,2 s da atmosfera: é a espera pelo oceano. O SIS2 leva 6 s e termina muito antes. O maior peso do MOM6 no total está na inicialização, de cerca de 30 s.
- **O sobrecusto em tempo não mostra os PETs a mais.** Em recursos (PETs × tempo total), o sistema acoplado consome o dobro da atmosfera sozinha: cerca de 19 760 contra 9 880 PET·s por dia simulado.
- **Com troca a cada 1800 s, o total sobe 7,5 s.** A atmosfera, com o cap, passa a ser a mais lenta, e o custo do cap aparece no total. Com 152 PETs, ele cabia na espera pelo oceano.
- **Com troca a cada 600 s, o total sobe 56 s.** A maior parte vem do oceano (+41 s, porque o MOM6, com `DT = 900 s`, passa a dar um passo por troca, 144 em vez de 96 por dia) e do mediador (+11 s). O cap sobe 35 s, mas a atmosfera ainda termina 6,5 s antes do oceano. O `c1-600` do C2, com a mesma configuração, deu 174,4 s, 2,3 s a menos.
- **Sem os diagnósticos**, cada troca custa cerca de 0,26 s no cap e 0,025 s no mediador, contra 0,48 s de integração do MPAS por passo de 600 s.
- **O trabalho do cap se repete por campo** (importação: `FieldGather` e `VMBroadcast` por campo; exportação: na versão medida, dois `MPI_Gather` e dois `MPI_Bcast` por campo, na média em caixas de 1°). O experimento C2 mediu o custo por campo (seção 9.5): 0,0182 s na exportação e 0,0004 s na importação, por campo e por troca. Com a exportação otimizada de 01/01/2027, a exportação cai para 0,0010 s, e o cap de C1, de 7,5 para 2,0 s a cada 3600 s (uma rodada). O total de C1 não diminui, porque o oceano passa a ser o mais lento.

Os diagnósticos têm três chaves, todas ligadas na linha de base (desligá-las muda a comparação bit a bit dos arquivos):

| Escrita | Chave | Arquivo |
| --- | --- | --- |
| `diag_export/` (cap da atmosfera) | `write_netcdf` em `&nuopc_netcdf` | `nuopc.input` |
| `monan2_import` (cap da atmosfera) | `write_import_diag` em `&nuopc_docn` | `nuopc.input` |
| `diag_import/mom6_import_*.nc` (mediador, `MED:write_import_fields`) | `write_import_diag` em `&mom6_output` | `mom6_output.nml` |

### 2.2 Referência com 152 PETs (24 e 25/12/2026)

Divisão 128 + 20 + 4, a do `nuopc.input` do repositório. Extrator v0.5, revisão `2fb9587`, três repetições com PASS contra a `BENCH-REF-7f89d92`. Média e amplitude, em segundos:

| Grandeza | Valor (s) |
| --- | ---: |
| C0: `total time` do MPAS | 77,99 (0,49) |
| C1: região `[ESMF]` | 141,26 (2,75) |
| C1 − C0 (+81 %) | 63,28 (2,61) |
| espera pelo oceano (Run OCN − Run MPAS) | 30,5 |
| inicialização a mais (estimativa por diferença) | ≈ 22,3 |
| cap da atmosfera | 7,57 (0,10) |
| mediador | 2,78 (0,14) |
| transferência nos conectores | 0,17 (0,05) |

Frequência de troca (uma rodada de cada, C0 da rep1):

| `dt_coupling` | C1 (s) | C1 − C0 (s) | Cap (s) | Mediador (s) | Espera pelo oceano (s) |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 3600 (média) | 141,3 | 63,3 | 7,6 | 2,8 | 30,5 |
| 1800 | 142,1 | 64,4 | 14,8 | 5,2 | 21,7 |
| 600 | 207,7 | 130,0 | 43,5 | 15,1 | 49,0 |
| 600, sem diagnósticos | 193,6 | 115,9 | 37,7 | 2,8 | 52,9 |

O que mudou de 152 para 164 PETs, a 3600 s:

| Grandeza | 152 PETs | 164 PETs |
| --- | ---: | ---: |
| C1 (s) | 141,3 | 120,5 (−15 %) |
| C1 × PETs (PET·s) | ≈ 21 500 | ≈ 19 800 (−8 %) |
| C1 − C0 | +81 % | +56 % |
| espera pelo oceano (s) | 30,5 | 0,6 |
| inicialização do OCN (s) | ≈ 22 | ≈ 30 |

Com 12 PETs a mais no oceano, a rodada termina antes e ainda consome menos PET·s, nos mesmos 3 nós. A inicialização do oceano ficou cerca de 8 s mais longa; a causa não foi investigada.

## 3. Como usar

Requisitos: um experimento acoplado que já roda na Jaci, com `atm_pet_count = 128`, `ocn_pet_count = 32` e `ice_pet_count = 4` no `nuopc.input` (o do repositório traz 20 PETs para o oceano, total de 152), um `atmosphere_model` compilado com o alvo autônomo e `PRECISION=double` (o mesmo usado por `tools/atmos/roda-repro-mpas-standalone.sh`), a partição `x1.*.graph.info.part.128` e Python 3.7 ou mais novo.

**Passo 1. Montar os dois diretórios.** Não altera o diretório da base.

```bash
B=$COUPLER_ROOT/tools/benchmark/custo-base
bash $B/prepara-experimentos.sh --base /caminho/exp-164 --dest bench-custo-base \
     --exe-c0 /caminho/MONAN-Model/atmosphere_model
```

O script lê o `nuopc.input` da base, confere `log_kind = 'multi'` e `log_level = 'info'` (necessários ao extrator), copia a configuração, liga por link simbólico o `INPUT/` e os arquivos grandes e grava `bench-custo-base/benchmark.info` com a revisão, os PETs e o número de passos. No `namelist.atmosphere` de C0 ele reescreve `config_start_time` e `config_run_duration` para coincidirem com `start_date` e `stop_date` do `nuopc.input` (S1). O `config_dt` fica o da base: no acoplado, o relógio do MPAS avança com o `config_dt` do `namelist.atmosphere`, e o `dt_atm` do `nuopc.input` não muda o passo. Se os dois diferirem, o script avisa; o `config_dt` usado fica no `benchmark.info`.

**Passo 2. Rodar C0.**

```bash
cd bench-custo-base/C0
bash $B/roda-c0-mpas.sh --npes 128
```

Gera `c0-mpas.pbs` (1 nó exclusivo, 128 ranks, mesmos módulos do `run_esmApp.jaci`), submete, espera o fim e confere que a tabela de timers saiu no `log.atmosphere.0000.out`.

**Passo 3. Rodar C1 com o perfil do ESMF.**

```bash
cd ../C1
bash $B/roda-c1-perfil.sh -n 164
```

O valor de `-n` é a soma dos PETs do `nuopc.input` (164; com a divisão do repositório, 152). Com total diferente de 152, o `prepara-experimentos.sh` escreve um aviso, que aqui é esperado.

O script chama o `run/run_esmApp.jaci` sem alterá-lo. O `.pbs` que ele gera só repassa ao job as variáveis de `#PBS -v`; por isso o `roda-c1-perfil.sh` põe à frente no `PATH` um intermediário, `shim/qsub`, que insere no `.pbs` os `export ESMF_RUNTIME_PROFILE=ON` e `ESMF_RUNTIME_PROFILE_OUTPUT="TEXT SUMMARY"` antes de chamar o `qsub` verdadeiro. O bloco inserido fica marcado com `# BENCH-PERFIL` no `esmApp-integrado.pbs`, para conferência.

**Passo 4. Extrair o custo.**

```bash
cd ..
module load cray-python                     # na Jaci: python3 >= 3.7
python3 $B/extrai_custo_base.py --bench "$PWD"
```

Saídas em `bench-custo-base/`:

| Arquivo | Conteúdo |
| --- | --- |
| `custo_base.md` | relatório com a decomposição, os componentes e os conectores |
| `custo_base.json` | os mesmos números, para comparar com C2 |
| `custo_base_regioes.csv` | todas as regiões do perfil do ESMF, com profundidade e região-mãe |
| `C1/balanceamento_c1.txt` e `.json` | relatório do `analisa_balanceamento_pets.py` sobre C1 |

**Repetições.** O tempo de um job na Jaci varia com a ocupação da rede. Para o benchmark, recomenda-se rodar C0 e C1 pelo menos três vezes cada, em diretórios separados (`--dest bench-custo-base-1`, `-2`, `-3`), e informar média e amplitude.

## 4. Custo do próprio perfil

O perfil do ESMF mede apenas as fases dos componentes e dos conectores, algumas centenas de regiões por passo, e o acréscimo esperado é pequeno. Na Jaci (24/12/2026), o job da V1, sem perfil, levou 153 s, e os três C1 com perfil, de 156 a 159 s: de 3 a 6 s a mais, uma rodada sem perfil só. Diferença bem maior que essa indica que o perfil interfere, e nesse caso use `ESMF_RUNTIME_PROFILE_OUTPUT=SUMMARY` (sem as tabelas por PET nos logs).

## 5. Custo por etapa e por campo dentro do mediador

Desde a versão 0.2, o acoplador marca regiões de tempo dentro do mediador (`src/shared/coupler_trace.F90`). Com `ESMF_RUNTIME_PROFILE=ON`, elas aparecem no `ESMF_Profile.summary` aninhadas em `[MED] RunPhase1`:

```
[MED] RunPhase1
  MED:get_atm_forcing
  MED:gather_atm_forcing            reunião da forçante na grade global (MPI)
  MED:go_to_flux_grid               oceano e gelo na malha de fluxo
    regrid:ocn2atm_sst:So_t>...     uma região por campo interpolado
    regrid:ocn2atm:So_u>...
  MED:compute_fluxes                física bulk NCAR
  MED:deliver                       exportação para o oceano e a atmosfera
    regrid:atm2ocn:Foxx_taux>...
  MED:write_import_fields           diagnóstico NetCDF
```

Toda interpolação feita por uma rota do mediador (`regrid_manager%apply`) ganha a sua região, com o nome da rota e dos campos de origem e destino no ESMF. O extrator soma essas regiões por nome, só dentro das fases Run (as da inicialização ficam de fora), e escreve as seções 4 (etapas do mediador, com a fração do tempo do MED) e 5 (interpolações por campo) do `custo_base.md`.

As etapas só locais (`zero_med_fluxes`, `ice_fraction_without_sis2`, `apply_native_fluxes`) não têm região própria: ficam no tempo próprio de `[MED] RunPhase1`, junto com o trabalho do NUOPC em torno da fase. Isso mantém o `MediatorAdvance` abaixo de 100 linhas de código.

**Exige um binário compilado com essa instrumentação.** Sem ela, as seções 4 e 5 do relatório dizem que não há regiões no perfil, e o resto do relatório não muda.

**Resultados.** As regiões só medem tempo: não tocam em campos nem em comunicação. A rodada deve sair idêntica bit a bit à linha de base, o que precisa ser confirmado uma vez na Jaci (`tools/dev/valida_rodada.bash`) antes de usar o binário no benchmark.

### 5.1 O que ainda não se mede

| Lacuna | Por quê | Como resolver |
| --- | --- | --- |
| custo por campo **medido** nos conectores | o conector do NUOPC executa a lista inteira numa só operação | experimento com a lista de campos reduzida, ou aceitar a estimativa proporcional (S6) |
| `inject_ocean_cells` e diagnósticos dentro do cap da atmosfera | o perfil separa a importação (`ATM:import`) da exportação (`ATM:export`), desde a 0.6, mas não o que há dentro de cada uma | regiões do `coupler_trace` nessas rotinas. O custo por campo no cap é o assunto do C2 (seção 9) |
| campos dentro da física bulk | `compute_fluxes` calcula todos os fluxos juntos | não se separa: o custo da física é por etapa |
| custo de memória | o `resources_used.mem` do PBS não é confiável na Jaci (C0 aparece com 4096 kb) | rodada à parte com `/usr/bin/time -v` em cada processo, seção 11.2 do roteiro de execução na Jaci |

### 5.2 Transferência e espera nos conectores

No modo concorrente, o mediador ocupa todos os PETs, e todo conector envolve todos eles. Um PET que termina o seu componente antes entra no conector seguinte e fica parado até a origem entregar os dados, e o perfil do ESMF conta essa parada como tempo do conector. Na rodada 3 de 23/12/2026, com 152 PETs, o `MPAS-TO-MED` levou 0,006 s no PET 0 (atmosfera, que chega com os dados prontos) e 83,7 s no PET 148 (gelo, que terminou cedo e esperou a atmosfera); o `OCN-TO-MED`, 0,003 s no PET 137 (oceano) e 28,2 s no PET 41 (atmosfera, que esperou o oceano). Com o máximo, quase todo o tempo de Run pareceria acoplamento.

Por isso, desde a versão 0.4, o extrator separa **transferência** e **espera**. Com as tabelas por PET (saída `TEXT`), a transferência é o acréscimo que o conector põe no caminho crítico. Cada PET *p* chega ao conector depois de um trabalho anterior *pre(p)* e fica nele *t(p)*; o último a chegar não espera ninguém, e o conector termina quando o último PET sai:

```
transferência = máx_p [ pre(p) + t(p) ] − máx_p pre(p)
```

| Conector | PETs considerados | Trabalho anterior *pre(p)* |
| --- | --- | --- |
| `X-TO-MED` | os PETs de X | Run de X no PET |
| `MED-TO-X` | todos os PETs | Run do MED mais os conectores `MED-TO-*` anteriores na sequência |

Os tempos são somas das 24 trocas; o máximo da soma aproxima a soma dos máximos quando o mesmo PET chega por último em todas as trocas. Na rodada 3 (tabelas dos 152 PETs):

| Conector | Campos | Máximo (s) | Máximo na origem (s) | Transferência (s) | Por campo e troca (s) |
| --- | ---: | ---: | ---: | ---: | ---: |
| `MPAS-TO-MED` | 13 | 83,72 | 0,288 | 0,056 | 0,00018 |
| `OCN-TO-MED` | 4 | 28,21 | 0,021 | 0,020 | 0,00021 |
| `ICE-TO-MED` | 6 | 0,008 | 0,008 | 0,008 | 0,00005 |
| `MED-TO-MPAS` | 7 | 0,055 | 0,055 | 0,004 | 0,00002 |
| `MED-TO-OCN` | 14 | 0,079 | 0,079 | 0,015 | 0,00005 |
| `MED-TO-ICE` | 16 | 0,111 | 0,111 | 0,032 | 0,00008 |

O máximo entre os PETs da origem não basta. No `MPAS-TO-MED`, ele inclui o desequilíbrio entre os próprios PETs da atmosfera: o Run do MPAS variou de 89,44 s a 89,72 s, e quem terminou antes esperou os demais dentro do conector (0,288 s no PET 119; 0,054 s no PET 80, o último a chegar). Nos `MED-TO-X`, o grupo que trabalha é o de destino, e o máximo inclui a espera pelo PET 0, cujo Run do MED é 0,05 s mais longo porque grava o diagnóstico `write_import_fields`. A transferência somada dos seis conectores é 0,135 s em 24 trocas, e o maior custo por campo e por troca é 0,00021 s.

Sem as tabelas por PET, só com o summary, vale a regra da versão 0.4:

| Situação | Transferência |
| --- | --- |
| conector que sai do mediador (`MED-TO-X`) | máximo (teto: inclui o atraso do PET mais lento do MED) |
| o PET do máximo é da origem | máximo: ninguém esperou a origem |
| o PET do mínimo é da origem | mínimo (piso: o PET mais rápido da origem) |
| nenhum dos casos | N/D |

Onde ficam as tabelas por PET: com a saída `TEXT` e `log_kind = 'multi'` (exigido pelo benchmark), o ESMF 8.9.1 grava a tabela de cada PET no próprio log do PET, depois da linha `**** Region Timings ****`, com as colunas Region, Count, Total, Self, Mean, Min e Max; não cria `ESMF_Profile.NNN` (esses arquivos só aparecem com `log_kind` igual a `none` ou `multi_on_error`). O extrator lê primeiro os logs (`C1/logs/PET*.esmApp.log`, para onde o `run_esmApp.jaci` os move, `C1/PET*.esmApp.log` ou os recortes em `C1/perfil_pet/`) e, se não houver tabela neles, os `ESMF_Profile.NNN`. Os logs inteiros ocupam cerca de 32 MB por rodada; para levar só o necessário, recorte as linhas `CPL-REL` (campos dos conectores) e a tabela: 
```bash
mkdir -p C1/perfil_pet
for f in C1/logs/PET*.esmApp.log; do
  { grep "CPL-REL" "$f"; sed -n '/Region Timings/,$p' "$f"; } > C1/perfil_pet/"$(basename "$f")"
done
```

O relatório diz qual fonte usou. Para conferir na Jaci:

```bash
ls C1/ESMF_Profile.* | wc -l                                  # 1: só o summary
grep -l "Region Timings" C1/logs/PET*.esmApp.log | wc -l      # 164: uma tabela por PET
```

A **espera** é o máximo menos a transferência, com o PET e o grupo que esperaram. A decomposição soma só as transferências na linha dos conectores e põe a espera em linha própria. As chamadas que o NUOPC faz durante a inicialização (`[X-TO-Y] RunPhase1` dentro de `[ESM] Init 1`) ficam fora das trocas.

O custo por campo divide a transferência pelo número de trocas e de campos do conector, lido no log do PET 0 (SUPOSIÇÃO S6: custo igual para todos os campos de um conector).

## 6. Suposições a conferir

| Id | Suposição | Onde | Como conferir |
| --- | --- | --- | --- |
| S1 | o MPAS autônomo integra exatamente o período do acoplado com `config_start_time` e `config_run_duration` reescritos, e a física é a mesma (só muda a origem da TSM: arquivo em C0, oceano em C1) | `prepara-experimentos.sh` | contar `Begin timestep` no log do MPAS de C0 e de C1 (`grep -c 'Begin timestep' C0/log.atmosphere.0000.out C1/log.atmosphere.0000*.out`): mesmo número; o `custo_base.md` mostra os dois |
| S2 | a atmosfera de C0 (1 nó exclusivo, 128 ranks) e a de C1 (bloco de 128 PETs alinhado a nó pelo `run_esmApp.jaci`) disputam os mesmos recursos | `roda-c0-mpas.sh` | banner `TOPO` do `esmApp_run.log` de C1 e o `PBS_NODEFILE` de C0 |
| S3 | o `.pbs` gerado pelo `run_esmApp.jaci` tem uma linha que começa com `exec bash` | `shim/qsub` | o intermediário para com erro se não tiver |
| S4 | as regras de cópia (INPUT/ e as entradas só lidas `x1.*`, `mpas_mesh.nc`, `OISST*.nc` e `grid_spec*.nc` por link; demais arquivos copiados; demais diretórios vazios) bastam para o experimento rodar sem escrever na base. Até a v0.4 os arquivos de mais de 50 MB iam por link, e o C1 do piloto regravou `MOM_IC.nc`, `tempsalt.nc`, `ucur.nc` e `vcur.nc` na base | `prepara-experimentos.sh` | depois de C1, `find <base> -newer benchmark.info -type f` deve sair vazio |
| S5 | o `ESMF_Profile.summary` do ESMF 8.9.1 tem cabeçalho `Region ... Count ... Mean (s) ... Max (s) ...`, profundidade pela indentação, e as regiões dos componentes se chamam `[MPAS] RunPhase1`, `[MPAS-TO-MED] RunPhase1` etc.; `Max (s)` é o total do PET mais lento | `extrai_custo_base.py` | abrir o primeiro `ESMF_Profile.summary` real e o `custo_base_regioes.csv` |
| S6 | todos os campos de um conector custam o mesmo (todos 2D, bilineares, entre o mesmo par de grades) | `extrai_custo_base.py` | listar os métodos no relatório dos conectores do PET 0 |
| S7 | o `time integration` do MPAS em C1 é comparável ao de C0, apesar de o cap chamar o núcleo em blocos de dt_coupling/config_dt passos | `extrai_custo_base.py` | as linhas "C0/C1: integração no tempo" do `custo_base.md` (soma de `Timing for integration step` no PET 0) ficam próximas |
| S8 | as regiões do `coupler_trace` aparecem no summary aninhadas na fase do componente, com o nome exato passado a `ESMF_TraceRegionEnter` | `extrai_custo_base.py` | procurar `MED:` e `regrid:` no `custo_base_regioes.csv` |
| S9 | o tempo de cada conector inclui espera (o mediador ocupa todos os PETs, e um PET que termina antes espera dentro do conector de saída) | `extrai_custo_base.py` | **confirmada** na rodada 3 de 23/12/2026: `MPAS-TO-MED` levou 0,006 s no PET 0 (atmosfera) e 83,7 s no PET 148 (gelo). Desde a 0.4, o extrator separa transferência e espera (seção 5.2) |
| S10 | com `log_kind = 'multi'` e saída `TEXT`, o ESMF 8.9.1 grava a tabela por PET no log do PET (`Region Timings`), e não em `ESMF_Profile.NNN` | `extrai_custo_base.py` | **confirmada** na rodada 3: só o `ESMF_Profile.summary` foi criado, e os 152 `logs/PET*.esmApp.log` têm a tabela |

## 7. Arquivos

| Arquivo | Papel |
| --- | --- |
| `prepara-experimentos.sh` | monta `C0/` e `C1/` a partir de um experimento que já roda |
| `roda-c0-mpas.sh` | gera o `.pbs` de C0, submete e espera |
| `roda-c1-perfil.sh` | roda C1 pelo `run_esmApp.jaci`, com o perfil do ESMF |
| `shim/qsub` | insere o perfil no `.pbs` antes do `qsub` verdadeiro |
| `extrai_custo_base.py` | lê C0 e C1 e escreve o relatório |
| `extrai_custo_veg.py` | compara os experimentos C2 entre si e com C1 |

## 8. Documentos relacionados

`docs/uso-analisa-balanceamento.md`, para o tempo por componente e o gargalo. `docs/uso-plan-layout.md`, para a topologia de nós. `tools/atmos/roda-repro-mpas-standalone.sh`, para compilar e conferir o `atmosphere_model` autônomo. `docs/arquitetura-acoplamento.md`, seção 5, para onde um componente de vegetação entraria.

## 9. Experimento C2: vegetação sintética

### 9.1 O que é

O modelo de dinâmica de vegetação ainda não está definido. O C2 mede o custo de acoplá-lo com um componente artificial, `VEG` (`src/caps/veg/`), ligado pelo grupo `&nuopc_veg` do `nuopc.input`. Ele não simula vegetação. Em cada troca:

```
 PETs 0..127:  MED→MPAS │ MPAS: importa n_volta campos, integra, exporta n_ida campos │ MPAS→VEG │ VEG: carga │ VEG→MPAS │ MPAS→MED │ MED
```

- a atmosfera exporta `veg_fields_in` campos pela rotina de média em caixas de 1° que usa nos campos reais;
- o componente gasta `veg_load` iterações de cálculo por célula e devolve `veg_fields_out` campos, cópias dos que recebeu;
- na troca seguinte, a atmosfera importa esses campos pelo caminho dos campos reais (reunião no PET 0, difusão a todos os PETs e, em cada célula, o valor da caixa de 1° em que ela está) e os **descarta**. A física não os vê, e os resultados não mudam.

O componente roda nos PETs da atmosfera, logo depois dela, como rodaria um modelo de superfície. O número total de PETs não muda.

| Pergunta | Como o C2 responde |
| --- | --- |
| Quanto custa acrescentar o componente? | tabela 1 de `custo_veg.md`: cap, conectores e carga, em separado |
| O custo do cap cresce em proporção ao número de campos? | tabela 2: reta T(n) = a + b·n ajustada a 1, 6, 12 e 20 campos. Proporcional se *a* é desprezível diante de *b·n* |
| O que muda quando o oceano deixa de ser o mais lento? | tabela 3: com a carga, ATM + VEG passa do oceano, e o custo que ficava escondido na espera aparece no tempo total |

A origem dos valores e a conta da carga estão na seção 9.6.

**O que o C2 não responde:** o custo da física de um modelo real, o efeito científico da vegetação e o custo de levá-la para dentro do MONAN-A.

### 9.2 Matriz de experimentos

| Nome | Ida:volta:carga | `dt_coupling` (s) | Para quê |
| --- | --- | ---: | --- |
| `c1-3600`, `c1-600` | sem vegetação | 3600 e 600 | referência com o binário novo |
| `v1`, `v6`, `v12`, `v20` | 1:1:0, 6:6:0, 12:12:0, 20:20:0 | 3600 | a reta do custo por campo |
| `v6-600`, `v20-600` | 6:6:0, 20:20:0 | 600 | custo com troca frequente |
| `v6-carga`, `v20-carga` | 6:6:700000, 20:20:700000 | 3600 | ATM + VEG bem mais lento que o oceano |

São 10 rodadas de cerca de 3 minutos de job. Na Jaci, a carga de 700 000 iterações leva 58,8 s por dia (2,4 s por troca, região `VEG:load`). O valor foi escolhido com 152 PETs, para passar com folga dos 30 s que faltavam à atmosfera para alcançar o oceano; com 164 PETs, em que os dois empatam, ficou igual para permitir a comparação. A carga cresce em proporção ao número de iterações.

### 9.3 Como rodar

Os comandos supõem o `bench.env` do roteiro (`REF`, `COUPLER_ROOT`, `B`, `BENCH`). A base é um experimento recém-preparado, que nunca rodou. Montagem, no nó de login:

```bash
source bench.env
bash $COUPLER_ROOT/tools/dev/valida_rodada.bash prepara bench-c2-base
sed -i -E 's/^( *ocn_pet_count *= *)[0-9]+/\132/' $REF/exp/bench-c2-base/nuopc.input
grep pet_count $REF/exp/bench-c2-base/nuopc.input      # esperado: 128, 32 e 4
P="bash $B/prepara-experimentos.sh --base $REF/exp/bench-c2-base --sem-c0"
C2=$BENCH/c2; mkdir -p $C2
$P --dest $C2/c1-3600
$P --dest $C2/c1-600   --dt-coupling 600
$P --dest $C2/v1       --veg 1:1:0
$P --dest $C2/v6       --veg 6:6:0
$P --dest $C2/v12      --veg 12:12:0
$P --dest $C2/v20      --veg 20:20:0
$P --dest $C2/v6-600   --veg 6:6:0   --dt-coupling 600
$P --dest $C2/v20-600  --veg 20:20:0 --dt-coupling 600
$P --dest $C2/v6-carga  --veg 6:6:700000
$P --dest $C2/v20-carga --veg 20:20:700000
```

Execução, uma rodada de cada vez (dentro de uma sessão `tmux`):

```bash
for e in c1-3600 v1 v6 v12 v20 c1-600 v6-600 v20-600 v6-carga v20-carga; do
  ( cd $C2/$e/C1 && bash $B/roda-c1-perfil.sh -n 164 -w 01:00:00 > roda-c1.out 2>&1 ) || { echo "parou em $e"; break; }
done
```

Extração:

```bash
module load cray-python
for e in $C2/*/; do python3 $B/extrai_custo_base.py --bench ${e%/} > ${e}extrai.out 2>&1 || echo "falhou: $e"; done
python3 $B/extrai_custo_veg.py --ref $C2/c1-3600 --ref $C2/c1-600 --saida $C2 $C2/v*/
```

O resultado fica em `$C2/custo_veg.md` e `$C2/custo_veg.json`.

### 9.4 Como ler, e os limites

- `ATM:veg_import` vem logo depois da importação real, em que o PET 0 grava o diagnóstico `monan2_import`; os outros PETs esperam por ele dentro da região da vegetação. Por isso, o relatório usa ali o PET mais rápido. Na exportação, usa o mais lento.
- Uma diferença C2 − C1 menor que a variação entre repetições de C1 (1,0 s com 164 PETs; 2,8 s com 152) não quer dizer nada. As tabelas 1 e 2 vêm das regiões do perfil e não sofrem disso.
- O `analisa_balanceamento_pets.py` não conhece o `VEG`: o tempo ocioso que ele mostra para a atmosfera inclui a vegetação. O `custo_base.md` do C2 já a soma à atmosfera ao dizer quem é o mais lento.
- A vegetação sintética fica na grade regular de 1° do cap da atmosfera. Um modelo real na malha do MPAS dispensaria a média em caixas, e o custo do cap seria outro.
- Antes da Jaci, o componente foi testado com o MPAS, o MOM6 e o SIS2 simulados (`tests/veg/confere-veg.bash`), numa grade e num número de PETs pequenos. Os tempos dessas rodadas não servem de estimativa para a Jaci.

### 9.5 Resultados na Jaci

**Com 164 PETs e a exportação otimizada (01/01/2027), resultado principal.** O cap passou a enviar ao PET 0 só as caixas que têm células de cada PET (`ordered_sum_to_root`, `mpas_cell_binning.F90`), com a mesma ordem de soma. Os campos da vegetação usam a mesma rotina. Com 20 campos em cada sentido: PASS contra a `BENCH164-REF`, 73 arquivos iguais. **Uma rodada de cada**, em `$BENCH/c2-export`; tempos em segundos por dia simulado:

| Experimento | Cap da atmosfera | Conectores | Total no acoplador | ATM + VEG | OCN | C2 − C1 no tempo total |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| `v1` | 0,04 | 0,16 | 0,20 | 77,1 | 85,6 | −0,4 |
| `v6` | 0,21 | 0,10 | 0,32 | 77,4 | 85,7 | −0,1 |
| `v12` | 0,41 | 0,11 | 0,52 | 77,6 | 86,5 | +0,2 |
| `v20` | 0,68 | 0,11 | 0,80 | 77,9 | 86,7 | +1,1 |
| `v6-600` | 1,26 | 0,67 | 1,92 | 88,7 | 126,0 | −1,1 |

Referências C1: 121,8 s a cada 3600 s e 173,9 s a cada 600 s. Os experimentos com carga e o `v20-600` não foram repetidos.

1. **A troca custa quase 9 vezes menos.** Com 6 campos em cada sentido, o custo por dia cai de 2,7 para 0,3 s a cada 3600 s e de 16,8 para 1,9 s a cada 600 s: 0,4 % e 2,5 % de C0.
2. **O custo continua proporcional ao número de campos** (R² de 0,9995 ou mais): 0,0010 s na exportação, que era 0,0182 s, e 0,0004 s na importação, por campo e troca.
3. **C2 − C1 não mede a vegetação nesta série.** O oceano é o mais lento, a espera por ele esconde o custo, e as diferenças são do tamanho da variação entre rodadas. Vale o total no acoplador.
4. **A 600 s, o que pesa é o acoplamento inteiro mais frequente.** C1 sobe 52 s: cerca de 40 s no oceano, que provavelmente passa a dar passos mais curtos, e cerca de 11 s no restante, valor compatível com o do mediador na série anterior. A vegetação quase não participa.

**Com 164 PETs e a exportação anterior (26/12/2026).** Validação bit a bit com 20 campos em cada sentido: PASS contra a `BENCH164-REF` (job 924920), 73 arquivos iguais e nenhum diferente. Matriz da seção 9.2, **uma rodada de cada**. Tempos em segundos por dia simulado:

| Experimento | Cap da atmosfera | Conectores | Total no acoplador | Carga | ATM + VEG | OCN | C2 − C1 no tempo total |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `v1` | 0,46 | 0,06 | 0,52 | 0 | 83,1 | 84,6 | +0,2 |
| `v6` | 2,64 | 0,08 | 2,72 | 0 | 85,1 | 83,6 | +1,1 |
| `v12` | 5,28 | 0,13 | 5,41 | 0 | 87,8 | 82,4 | +2,4 |
| `v20` | 8,86 | 0,11 | 8,97 | 0 | 91,6 | 85,3 | +6,0 |
| `v6-600` | 16,18 | 0,61 | 16,79 | 0 | 135,8 | 124,2 | +9,1 |
| `v20-600` | 52,86 | 0,86 | 53,73 | 0 | 173,1 | 123,2 | +44,1 |
| `v6-carga` | 2,72 | 0,05 | 2,77 | 58,8 | 144,2 | 83,8 | +59,1 |
| `v20-carga` | 9,03 | 0,06 | 9,09 | 58,8 | 150,5 | 83,5 | +65,2 |

1. **Custo de acrescentar o componente.** Sem carga, 6 campos em cada sentido custam 2,7 s por dia com troca a cada 3600 s e 16,8 s a cada 600 s. Quase tudo está no cap da atmosfera. A inicialização do componente e dos conectores leva cerca de 0,1 s por rodada.
2. **O custo do cap é proporcional ao número de campos.** A 3600 s, com quatro números de campos, R² é maior que 0,999 e a parte fixa é pequena. A exportação custa 0,0182 s por campo e troca, e a importação, 0,0004 s: 98 % do custo está na exportação. O valor é coerente com os campos reais: 13 exportados e 7 importados dariam 0,24 s por troca, contra 0,26 s medidos sem os diagnósticos (seção 2.1).
3. **Com a atmosfera e o oceano equilibrados, o custo aparece no tempo total.** Sem a espera de 30 s, a vegetação faz ATM + VEG passar logo o oceano. A carga de 58,8 s entra inteira no total. Com `v1`, `v6` e `v12` a 3600 s, C2 − C1 fica perto da variação entre repetições de C1 (1,0 s) e não é medida firme; com `v20` e a 600 s, a diferença é clara.

**Com 152 PETs (25/12/2026), referência.** PASS contra a `BENCH-REF-7f89d92`, com a `develop` em `a9e0668`, com a vegetação desligada (job 923867) e com 20 campos em cada sentido (job 923869). Uma rodada de cada:

| Experimento | Cap da atmosfera | Conectores | Total no acoplador | Carga | ATM + VEG | OCN | C2 − C1 no tempo total |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `v1` | 0,45 | 0,05 | 0,50 | 0 | 82,9 | 113,2 | +1,4 |
| `v6` | 2,66 | 0,10 | 2,76 | 0 | 85,1 | 113,5 | +3,1 |
| `v12` | 5,32 | 0,11 | 5,43 | 0 | 87,7 | 112,2 | +1,1 |
| `v20` | 9,18 | 0,13 | 9,30 | 0 | 92,0 | 110,0 | −1,7 |
| `v6-600` | 16,04 | 0,69 | 16,73 | 0 | 135,5 | 168,6 | 0,0 |
| `v20-600` | 55,01 | 0,77 | 55,79 | 0 | 176,4 | 164,0 | +10,5 |
| `v6-carga` | 2,65 | 0,05 | 2,71 | 58,9 | 144,2 | 111,2 | +32,1 |
| `v20-carga` | 8,88 | 0,06 | 8,95 | 58,9 | 150,2 | 111,1 | +39,3 |

O custo no acoplador é praticamente o mesmo nas duas divisões, porque depende dos PETs da atmosfera, que são 128 em ambas. O que muda é a última coluna: com 152 PETs, a espera pelo oceano (30 s) escondia o custo da vegetação, e a mesma carga de 58,9 s acrescentava só 32 a 39 s ao total.

Na versão medida (até 01/01/2027), a exportação tem custo elevado porque, a cada campo, cada um dos 128 PETs envia ao PET 0 a grade global inteira duas vezes, as somas e as contagens (133 MB no total), embora tenha só cerca de 320 células, e o PET 0 soma as 128 grades em ordem.

Com a exportação atual, a 60 km, a dos 13 campos reais caiu de 5,8 para 0,3 s por dia com 128 PETs e de 44,6 para 0,4 s com 1024 (`../escala-mpas/README.md`, seção 6.2).

### 9.6 Como os dados sintéticos são gerados e qual é a conta da carga

Não há arquivo de dados nem gerador de números. Os campos são cópias de variáveis que o MONAN-A acabou de calcular, e a carga é uma conta artificial, sem processo biológico.

**1. Campos de ida** (`sample_member`, `src/caps/atmos/mpas_veg_exchange.F90`). O campo *k* recebe uma de quatro variáveis de superfície, em rodízio:

| `mod(k − 1, 4)` | Campos | Variável do MONAN-A | Unidade |
| ---: | --- | --- | --- |
| 0 | 1, 5, 9, 13, 17 | temperatura a 2 m (`t2m`) | K |
| 1 | 2, 6, 10, 14, 18 | umidade específica a 2 m (`q2m`) | kg/kg |
| 2 | 3, 7, 11, 15, 19 | vento zonal a 10 m (`u10`) | m/s |
| 3 | 4, 8, 12, 16, 20 | vento meridional a 10 m (`v10`) | m/s |

Os valores são reais e mudam no espaço e a cada troca, mas se repetem: com 20 campos, há só 4 conteúdos distintos. No dicionário de campos, eles aparecem como adimensionais (unidade `1`), com os nomes `Sv_a2v_01` a `Sv_a2v_20`, porque nenhum tem significado próprio. Uma variável que o modelo não forneça vira zero.

**2. Caminho até o VEG.** Cada campo sai das células próprias do PET, sem halo, pela rotina dos campos reais (`state_set_fields` e `cells_to_grid`): média das células de cada caixa de 1° e preenchimento das caixas vazias com a média das vizinhas. O conector `MPAS-TO-VEG` leva o resultado a uma grade igual (360 × 180, a mesma divisão entre PETs), com interpolação bilinear. Como as duas grades coincidem, o valor não muda. O custo dessa etapa é o mesmo de um campo real, porque não depende dos valores.

**3. A carga** (`relax`, `src/caps/veg/veg_synthetic_load.F90`). Em cada caixa da grade, com *x* igual ao valor do primeiro campo de ida (temperatura a 2 m), `veg_load` passos de:

```
estado = x                                          (valor inicial)
d      = x − estado
estado = estado + 0,01 · d / (1 + d²)               (repetido veg_load vezes)
```

É uma relaxação não linear do estado em direção a *x*. Como o estado começa em *x*, *d* é sempre zero e o resultado é igual à entrada: a conta só gasta tempo, e isso é proposital, para que a saída não dependa da carga.

- **Onde:** em todas as caixas da grade, sobre terra e sobre oceano. Com 128 PETs, a divisão é de 16 × 8 blocos, de 484 a 529 caixas por PET. A carga é quase igual entre os PETs (diferença de até 9 %).
- **Quantas vezes:** uma por troca, qualquer que seja o número de campos.
- **Por que o compilador não a elimina:** cada passo usa o resultado do anterior, e o estado final é exportado. Pelas regras de ponto flutuante, o compilador não pode supor que `x − x` seja zero (não é, para NaN ou infinito), a menos que se use `-ffast-math`, que o projeto não usa. A medida confirma: o tempo cresce com `veg_load`.
- **Como os 700 000 foram escolhidos:** pelo tempo, não por um modelo de vegetação. Queria-se passar com folga dos 30 s por dia que a atmosfera esperava pelo oceano, com 152 PETs. A 5,8 ns por passo, medidos fora da Jaci, a previsão era de 49 s por dia. Na Jaci foram 58,9 s, cerca de 6,6 ns por passo no PET com 529 caixas.

**4. Campos de volta** (`update_export`, `src/caps/veg/VEG_synthetic_cap.F90`). O campo de volta *k* é a cópia do campo de ida `mod(k − 1, n_ida) + 1`. Se há mais campos de volta que de ida, a lista de ida recomeça: com 3 de ida e 7 de volta, a volta traz 1, 2, 3, 1, 2, 3, 1. Se há menos, os últimos de ida não voltam. Na primeira troca, a atmosfera recebe zeros, o valor inicial da exportação do VEG.

O descarte acontece em `mpas_veg_import` (`mpas_veg_exchange.F90`): os valores chegam às células num vetor local (`discarded`), que é apagado ao fim da rotina. Eles nunca são copiados para o contorno do MONAN-A (`atm_bnd`).

**5. O que isso não representa**

| Vegetação real | C2 |
| --- | --- |
| fotossíntese, transpiração, carbono, fenologia, dinâmica de população | nenhum processo; uma conta repetida |
| recebe radiação, precipitação, CO₂ e estado do solo | recebe temperatura, umidade e vento, repetidos |
| devolve albedo, rugosidade, índice de área foliar e fluxos, que mudam a atmosfera | devolve cópias, descartadas; não há retroação |
| calcula só sobre terra, com custo que varia com o tipo de vegetação, a hora e a estação | calcula em todas as caixas, com custo uniforme e constante |
| guarda estado entre passos, lê condições iniciais, grava reinício e saídas | sem memória entre trocas, sem entrada nem saída de arquivos |
| usa muita memória, com vários tipos de planta e camadas de solo por célula | usa um valor por caixa, que cabe na memória cache |

Por isso, os tempos do cap e dos conectores valem para um modelo real que troque o mesmo número de campos nessa grade. O tempo da carga não é estimativa do custo de uma vegetação real: serve só para mostrar o que acontece quando ATM + VEG passa a ser o mais lento.

## 10. O que muda com a resolução das grades

Os tempos deste documento valem para uma só configuração: malha da atmosfera com 40 962 células (cerca de 120 km), `config_dt` de 600 s, oceano de 180 × 155 pontos e troca numa grade regular de 1° (360 × 180). A atmosfera sozinha e o sistema acoplado, com o oceano na grade atual, foram medidos também a 60 km (`../escala-mpas/README.md`). O C2 também, com a troca em 0,5° (seção 6.4 do mesmo documento). A grade fina do oceano não: o que se diz dela abaixo é estimativa.

| O que aumenta | Efeito esperado |
| --- | --- |
| malha da atmosfera, de 120 para 60 km, com os mesmos 128 PETs | 4 vezes mais células e o dobro de passos: até cerca de 8 vezes mais cálculo. O custo de cada troca quase não muda, porque a grade de 1° é a mesma, e passa a pesar menos em proporção |
| PETs da atmosfera, para compensar a malha mais fina | com a exportação atual, o custo de cada troca quase não cresce: a 60 km, o cap vai de 4,0 s por dia com 128 PETs a 5,0 s com 1024. Com a anterior, ia de 9,5 a 49,5 s |
| grade de troca, de 1° para 0,5° | 4 vezes mais pontos por campo na difusão e na importação. Medido a 60 km com o cap anterior à troca agrupada: o cap passa de 4,3 para 7,8 s por dia com 512 PETs, e cada campo da vegetação custa cerca de 10 vezes mais que a 120 km em 1°. Com a troca agrupada, o custo por campo em 0,5° caiu quase 9 vezes |
| grade do oceano | o custo do cap da atmosfera não muda. As interpolações com o oceano crescem, a partir de um valor hoje pequeno. O oceano fica mais lento, e a divisão 128 + 32 + 4 deixa de ser equilibrada |

### 10.1 Exemplo: 6 campos em cada sentido

Na configuração de 60 km adotada, com troca em 0,5°, tudo foi medido, menos o valor marcado com ≈ (`../escala-mpas/README.md`, seção 6.4):

| PETs da atmosfera, 60 km, troca em 0,5° | Atmosfera (s/dia) | Troca a cada 3600 s | Troca a cada 300 s |
| --- | ---: | ---: | ---: |
| 512, troca agrupada | 127 | 0,4 s (0,3 %) | 4,5 s (3,6 %) |
| 512, cap anterior | 127 | 2,3 s (1,8 %) | 29,5 s (23 %) |
| 1024, troca agrupada | 68 | 1,2 s (1,8 %) | 14,1 s (21 %) |
| 1024, cap anterior | 68 | 3,0 s (4,4 %) | ≈ 36 s (53 %) |

Em 1°, só a primeira linha da tabela seguinte foi medida por inteiro. Nas de 60 km, a atmosfera sozinha é medida, e a troca é calculada: exportação medida dos 13 campos ÷ 13 × 6, importação de 0,0004 s por campo e troca e conectores como no C2. As porcentagens são em relação à atmosfera sozinha:

| Malha e PETs da atmosfera, troca em 1° | Atmosfera (s/dia) | Troca a cada 3600 s | Troca a cada passo da atmosfera |
| --- | ---: | ---: | ---: |
| 120 km, 128 PETs (medido) | 77 | 0,3 s (0,4 %) | 1,9 s (2,5 %), a cada 600 s |
| 60 km, 128 PETs | 518 | ≈ 0,3 s (0,1 %) | ≈ 4 s (1 %), a cada 300 s |
| 60 km, 512 PETs | 127 | ≈ 0,3 s (0,3 %) | ≈ 4 s (3 %), a cada 300 s |
| 60 km, 1024 PETs | 68 | ≈ 0,3 s (0,5 %) | ≈ 4 s (6 %), a cada 300 s |

Com a exportação anterior, que crescia com os PETs, a troca a cada passo custaria mais que a própria atmosfera com 1024 PETs. Com a atual, o custo em 1° fica pequeno em todas as linhas. As contas de 60 km em 1° usam a importação e os conectores medidos com 128 PETs e podem estar subestimadas, sobretudo com 1024: em 0,5°, os dois cresceram com os PETs.

### 10.2 A resolução da grade de troca

O padrão é 1° (360 × 180), e os resultados deste documento são dessa grade, salvo onde se diz 0,5°. A chave `exchange_res_deg` de `&nuopc_atm` a muda sem recompilar, de 0,25° a 1°, ao mesmo tempo no cap da atmosfera, na malha de fluxo do mediador e na vegetação sintética (`grid_res_deg` continua a mudar só os arquivos de diagnóstico). Outra resolução muda os resultados e pede uma linha de base nova. O teste de 0,5° a 60 km está em `../escala-mpas/README.md`, seção 6.3.

- **Memória no PET 0.** A exportação recebe ali só as caixas com células, no máximo cerca de 4 MB por campo a 60 km. Na versão anterior, eram 133 MB com 128 PETs e cerca de 1 GB com 1024.
- **Refinar só a grade de troca não traz detalhe novo.** A malha de 120 km tem menos células (40 962) do que a grade de 1° tem caixas (64 800), e as caixas vazias já são preenchidas pelas vizinhas.
- **Refinar só a malha perde detalhe na troca.** Com 60 km (163 842 células), cada caixa de 1° faz a média de cerca de 2,5 células, e de 4 perto do equador. A vegetação receberia essa média.

### 10.3 Consequências para a vegetação

O limite entre custo aceitável e custo elevado, medido aqui, não pode ser levado direto para outra resolução. C0 e C1 já foram medidos com o MONAN a 60 km. O C2 também, com a troca em 0,5°. Falta o oceano na grade operacional, com uma divisão de PETs que os equilibre (seção 10.4). Um modelo de vegetação na malha do MPAS dispensaria a média em caixas, e boa parte destas contas não se aplicaria a ele.

### 10.4 Estimativa para a janela operacional de 2 horas

A operação prevista no CPTEC dá 2 horas e 30 nós da Jaci ao sistema acoplado, com o MONAN a 60 km e o MOM6 e o SIS2 numa grade compatível, ainda não definida. **Com 656 PETs, a estimativa é de 27 a 39 dias simulados na janela; com 1312, de 51 a 74.** A atmosfera e o cap foram medidos a 60 km; o oceano é estimado, e é ele que limita todas as linhas.

| PETs (atmosfera + oceano + gelo) | Nós | Atmosfera + cap (medido) | Oceano (estimado) | Tempo por dia simulado | Dias em 2 h, ideal | Com 30 % de margem |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 164 (128 + 32 + 4) | 3 | 514 s | 663 s | 674 s | 10 | 7 |
| 328 (256 + 64 + 8) | 4 | 252 s | 332 s | 342 s | 20 | 14 |
| **656 (512 + 128 + 16)** | **6** | **126 s** | **166 s** | **177 s** | **39** | **27** |
| 1312 (1024 + 256 + 32) | 11 | 67 s | 83 s | 94 s | 74 | 51 |

Os nós supõem 128 PETs por nó e nós separados para cada componente.

**A conta.** Tempo por dia = máx(atmosfera + cap, oceano) + 11 s do mediador; dias = (7200 − 300) ÷ tempo por dia.

- **Oceano:** tempo medido na grade atual (82,8 s com 32 PETs) × 8, por uma grade com o dobro da resolução e metade do passo, com escalabilidade ideal. É a hipótese mais incerta.
- **Mediador:** 2,7 s medidos × 4, por cautela.
- **Inicialização (5 minutos) e margem de 30 %:** hipóteses.

**Trinta nós bastam?** Pela estimativa, sim, para previsões de até 30 dias: 6 nós dão 27 dias com margem, e 11 nós, 51. A resposta final depende do prazo de previsão, ainda não definido. Assimilação de dados, pré e pós-processamento não estão na conta.

**Efeito da vegetação,** com 6 campos em cada sentido e sem o cálculo dela: a troca de hora em hora, medida em 0,5°, caberia na espera pelo oceano estimado: 0,4 s com 512 PETs e 1,2 s com 1024. A cada passo de 300 s, a troca da vegetação custa 4,5 s com 512 PETs e 14,1 s com 1024.

## 11. O que os resultados indicam para a vegetação

Os tempos de C1 e do C2 foram medidos, com 164 PETs e a exportação otimizada do cap (seção 9.5) e, a 60 km, com a troca agrupada (`../escala-mpas/README.md`, seção 6.4); a vegetação dentro do MONAN-A e o modo concorrente **não foram testados**, e os seus números são inferências ou estimativas.

### 11.1 Direção preliminar: o custo da troca decide só com muitos PETs e troca a cada passo

Com 6 campos em cada sentido, só a troca, sem o cálculo da vegetação, a 120 km e em 1° (medido antes da troca agrupada):

| Frequência de troca | Exportação anterior | Exportação atual | Em relação a C0 | Origem do número atual |
| --- | ---: | ---: | ---: | --- |
| uma vez por dia | ≈ 0,1 s | ≈ 0,01 s | 0,02 % | calculado: 0,3 s ÷ 24 |
| a cada 3600 s | 2,7 s | 0,3 s | 0,4 % | medido, uma rodada |
| a cada 1800 s | ≈ 5,5 s | ≈ 0,6 s | 0,8 % | calculado, proporcional às trocas |
| a cada 600 s (passo da atmosfera) | 16,8 s | 1,9 s | 2,5 % | medido, uma rodada |

Com a exportação anterior, a troca a cada passo custava 22 % de C0, e a direção preliminar era levar essa parte ao núcleo do MONAN-A. Com a atual, o custo da troca a 120 km é pequeno em todas as frequências.

**A 60 km, com troca em 0,5° e 512 PETs, o custo também ficou pequeno.** Com a troca agrupada, são 0,3 % da atmosfera de hora em hora e 3,6 % a cada passo de 300 s. Com o cap anterior, eram 1,8 % e 23 %, e a troca a cada passo favorecia o núcleo.

**Com 1024 PETs, a troca a cada passo volta a pesar.** São 1,8 % da atmosfera de hora em hora, mas 21 % a cada 300 s (14,1 s por dia). Hoje a espera pelo oceano esconde esse custo; com um oceano mais rápido, ele apareceria no tempo total.

| Frequência de troca, 60 km e 0,5° | 512 PETs | 1024 PETs |
| --- | --- | --- |
| de hora em hora | 0,3 %: acoplador | 1,8 %: acoplador |
| a cada 300 s | 3,6 %: custo aceitável | 21 %: custo elevado, favorece o núcleo |

Além do custo, a escolha para processos rápidos depende de outros pontos, que também favorecem o núcleo:

- **Falta um intervalo de troca próprio.** Hoje a vegetação não pode trocar com mais frequência que o oceano: `dt_veg` só aceita múltiplos de `dt_coupling` (`src/shared/veg_config.F90`), a sequência do driver tem um só laço (`src/driver/esm.F90`), e o cap da atmosfera integra `dt_coupling` inteiro a cada chamada (`src/caps/atmos/mpas_cap_MONAN.F90`). Um laço interno dado por `run_sequence_file` não resolve: a atmosfera avançaria tempo demais. Trocar a cada 600 s obriga todo o sistema a fazê-lo, e C1 sobe de 122 para 174 s por dia. A 60 km, trocar a cada 300 s leva C1 de cerca de 170 para 220 s, sobretudo pelo oceano e pelo mediador. Com um intervalo próprio, o total ficaria perto de 125 s (estimativa), mas é preciso alterar o driver e o cap e validar de novo.
- **A resposta da vegetação chega com um ciclo de atraso.**
- **A troca passa por uma grade regular,** que perde detalhe em relação à malha do MPAS, mais em 1° que em 0,5° (seção 10.2).

### 11.2 Como o custo no núcleo é inferido

O custo da vegetação dentro do MONAN-A é deduzido do que se mediu no acoplador, sem a troca de campos, que o núcleo dispensaria:

```
T_acoplador = T_calculo + T_troca        T_nucleo ≈ T_calculo
T_acoplador − T_nucleo ≈ T_troca
```

`T_calculo` é o tempo do próprio modelo de vegetação, ainda desconhecido, e se cancela na diferença. `T_troca` é o **custo adicional da troca no acoplador**: 0,3 s por dia a cada 3600 s e 1,9 s a cada 600 s, a 120 km; a 60 km, 0,4 s a cada 3600 s e 4,5 s a cada 300 s com 512 PETs, e 1,2 e 14,1 s com 1024. A inferência supõe, sem teste, que:

- o cálculo custa o mesmo nos dois lugares, com os mesmos PETs e a mesma frequência;
- no núcleo, ler os campos, já na memória de cada PET, tem custo próximo de zero;
- a vegetação não torna mais lento o restante do MONAN-A.

Por essa conta, o núcleo tem o menor custo computacional nas duas frequências, mas a diferença é pequena, exceto na troca a cada 300 s com 1024 PETs. O acoplador mantém a vegetação como componente separado, mais fácil de manter e de substituir.

**Uma combinação possível,** também não testada: a parte rápida da vegetação (fotossíntese, transpiração) no núcleo, a cada passo, e a parte lenta (área foliar, biomassa) no acoplador, em trocas pouco frequentes.

### 11.3 Alternativa: vegetação em modo concorrente

No C2, o `VEG` roda nos PETs da atmosfera, logo depois dela, e os tempos se somam. Ele também poderia ter PETs próprios e rodar ao mesmo tempo que a atmosfera, como o MOM6 e o SIS2. O código atual não faz isso: a posição `VEG` está presa aos PETs do `ATM` em `src/driver/driver_layout.F90`, e a ordem da troca, em `insert_vegetation` (`src/driver/run_sequences.F90`).

A tabela compara os dois modos com uma terceira opção, somar os mesmos 96 PETs à atmosfera e manter a sequência. Caso `v6-carga`: 6 campos em cada sentido, carga artificial de 58,8 s, troca a cada 3600 s. Tempos em segundos por dia simulado:

| Grandeza | Sequencial, 128 PETs (medido) | Sequencial, 224 PETs (estimado) | Concorrente, 128 + 96 PETs (estimado) |
| --- | ---: | ---: | ---: |
| PETs no total | 164 | 260 | 260 |
| cálculo da atmosfera | 75 | 43 | 75 |
| cap, com os campos da vegetação | 10 | 18 | 10 |
| cálculo da vegetação | 59 | 34 | 78, ao mesmo tempo |
| atmosfera + vegetação | 144 | 94 | 85 |
| tempo total | 180 | ≈ 133 | ≈ 124 |
| recursos (PET·s) | 29 600 | ≈ 34 600 | ≈ 32 200 |

A tabela usa o cap anterior; as estimativas supõem escalabilidade ideal e aquele cap, proporcional aos PETs da atmosfera. As parcelas foram arredondadas. Com o cap atual, de 2 s, as duas opções de 260 PETs ficariam abaixo do oceano (84 s), e o tempo total seria praticamente o mesmo (conta, sem medida).

- **Só compensa se o cálculo da vegetação for pesado.** Com essa carga, que não representa uma vegetação real, o total cairia cerca de 31 %, com 9 % mais recursos. Com uma vegetação de 3 s por dia, o ganho seria de no máximo 3 s.
- **Não reduz o custo da troca,** que não depende de onde a vegetação calcula.
- **A resposta da vegetação chega um ciclo mais tarde.** Isso pouco afeta a área foliar, mas prejudicaria a fotossíntese e a transpiração, que seguem o ciclo diurno.
- **Somar os PETs à atmosfera é tão bom quanto,** com o cap atual, e não tem esse atraso.

O modo sequencial, o mais simples, continua a ser o sugerido. Nenhum teste do modo concorrente está previsto.
