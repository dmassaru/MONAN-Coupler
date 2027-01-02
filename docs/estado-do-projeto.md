# Estado do projeto: refatoração do MONAN-Coupler

Documento de passagem, para retomar o trabalho em outra sessão ou com outra pessoa. Atualizado na R-FASE13-39 (08/10/2026): a validação passa a usar o `nuopc.input` da raiz. A seção 9, de 26/12/2026, resume o benchmark do acoplamento, feito num fork. A versão longa anterior, com o andamento etapa por etapa, está em [`historico/estado-do-projeto-ate-fase12.md`](historico/estado-do-projeto-ate-fase12.md).

## 1. O projeto

O MONAN-Coupler acopla a atmosfera MONAN-A 2.0 (baseada no MPAS-A) ao oceano MOM6 e ao gelo marinho SIS2 por ESMF/NUOPC, com um mediador próprio para os fluxos ar-mar. A refatoração tem uma regra única: melhorar a estrutura sem mudar nenhum resultado, conferido bit a bit contra uma linha de base a cada etapa. A arquitetura atual está em [`arquitetura-acoplamento.md`](arquitetura-acoplamento.md).

## 2. Ambiente

| Item | Valor |
| --- | --- |
| Repositório | `GTA-DIMNT-CPTEC/MONAN-Coupler`, a partir do commit `ea10fb6` do `develop` |
| Ramos | `develop`, com a refatoração integrada (tag `refatoracao-integrada`); `refactor/principal`, o ramo de trabalho das etapas; cada etapa validada tem a tag `faseN-NN-validada` |
| Instalação na Jaci | `/p/projetos/gta/daniel.massaru/refatorado/Coupler-Install/MONAN-Coupler` |
| Produção (não usar para validar) | `/p/projetos/gta/daniel.massaru/coupling/Coupler-Install/MONAN-Coupler` |
| Linhas de base | `/p/projetos/gta/daniel.massaru/refatorado/baseline/` |
| Rodadas de validação | `/p/projetos/gta/daniel.massaru/refatorado/exp/<nome>` |
| Compilador e bibliotecas | Cray PrgEnv-gnu (gfortran), MPICH, ESMF 8.9.1, NetCDF 4.9 |
| Configuração de validação | 128 + 20 + 4 PETs, concorrente, SIS2 dinâmico, 24 passos de 3600 s (29 a 30/03/2026) |

## 3. Fases

| Fase | Assunto | Etapas | Situação |
| --- | --- | --- | --- |
| 1 | código morto, duplicação e remendos; módulos comuns; driver reescrito | R-FASE1-01 e 2 correções | concluída |
| 2A, 2B | interpolação plugável (`src/regrid`), sem BLOCK, compilação sem FMA, procedimentos de módulo | 6 | concluída |
| 3 | calendário pelo `ESMF_Time`, `nc_writer`, comentários sem histórico, linha de base R-NOFMA-02 | 4 | concluída |
| 4, 5 | rotinas longas em etapas, ferramentas de conferência local, limpeza de comentários e scripts | 15 | concluída |
| 6 a 9 | código limpo: conferências num comando, testes com valor esperado, estado explícito, módulos coesos, duplicação | 31 | concluída (`fase9-07-validada`) |
| 10 | decisões que mudam resultados (seção 6) | uma etapa por decisão | aguardando decisões |
| 11 | arquitetura de acoplamento: mapa, catálogo de malhas, mediador por fases, conferência, esquemas de pesos | R-FASE11-01 a 26 | concluída (`fase11-26-validada`) |
| 12 | identificadores Fortran em inglês; tabelas em `tools/dev/nomes/`; documentação de trabalho mais curta | R-FASE12-01 a 07 | concluída (`fase12-07-validada`) |
| 13 | código de produção limpo e de fácil manutenção (NTC de análise da arquitetura): defeitos C1 a C5, comentários, registro com níveis, dicionário com nomes longos e CF, campos internos do mediador por nome, exportação do mediador pelo mapa, camadas sem variáveis globais, configuração por grupo e por modelo (`COMPONENTS`), sequência de execução como texto, mapa por grupos, anúncio comum e cap modelo, limpezas finais, física do mediador pela posição em `MED_FIELDS`, repasse do oceano para a malha de fluxo pelo mapa | R-FASE13-01 a 35 (com 29-FIX01); 31 e 32 feitas depois do fechamento | concluída (`fase13-32-validada`); etapa por etapa no [`CHANGELOG.md`](CHANGELOG.md) |
| 14 | validação do DOCN e do DATM, com linhas de base próprias; em seguida, o bloco D da fase 13 (P6c, P6b e P4b) | 14-01 a 14-07 (NTC de análise da arquitetura, v5, capítulo 10) | aguardando as decisões do GT da seção 6 |

O que cada etapa mudou está no [`CHANGELOG.md`](CHANGELOG.md) (resumo) e em [`historico/CHANGELOG-ate-fase12.md`](historico/CHANGELOG-ate-fase12.md) (texto completo).

## 4. Linhas de base

| Rótulo | Código | FMA | Uso |
| --- | --- | --- | --- |
| R-REF-00 | `ea10fb6` | ligada | registro histórico |
| R-NOFMA-01 | `ea10fb6` | desligada | referência das fases 2A a 3 |
| **R-NOFMA-02** | `fase3-03-validada` | desligada | **referência atual** (73 arquivos) |
| BENCH-REF-7f89d92 | `7f89d92` | desligada | referência do benchmark, em `/p/projetos/gta/daniel.massaru/bench-acoplamento/baseline/` (73 arquivos) |
| BENCH164-REF | `a9e0668` | desligada | referência do benchmark com 164 PETs (128 + 32 + 4), na mesma pasta (73 arquivos) |

O MANIFEST da R-NOFMA-02 só se altera com `tools/dev/anota-linha-base.bash`. O `nuopc.input` da raiz (chaves por modelo) reproduz a R-NOFMA-02 bit a bit, conferido na rodada R-NUOPC-RAIZ (08/10/2026). Desde a R-FASE13-39, a validação usa o `nuopc.input` da raiz (`NUOPC=base` no `prepara` volta ao da linha de base). Detalhes em [`validacao-refatoracao.md`](validacao-refatoracao.md) e [`uso-linha-base.md`](uso-linha-base.md).

## 5. Como validar e entregar uma etapa

1. Conferências locais: `tools/dev/confere-tudo.bash HEAD` antes do commit (`HEAD~1` depois; `-i` quando só mudam comentários). Ver [`conferencias-locais.md`](conferencias-locais.md).
2. Um commit, autor Daniel Massaru Katsurayama <dmassaru@gmail.com>, sem linhas de coautoria nem marcas de ferramentas; `git format-patch -1 --stdout > R-FASEnn-NN.patch`, com `head -1` e `md5sum` informados.
3. Na Jaci, um comando por vez:

```bash
export COUPLER_ROOT=/p/projetos/gta/daniel.massaru/refatorado/Coupler-Install/MONAN-Coupler
cd $COUPLER_ROOT
git am ../R-FASEnn-NN.patch
source run/setenv-gnu.bash > /tmp/setenv.txt 2>&1
make
bash tools/dev/valida_rodada.bash prepara <nome>
bash tools/dev/valida_rodada.bash submete <nome>
bash tools/dev/valida_rodada.bash compara <nome>
```

4. Esperado: PASS, 73 iguais e o relatório de acoplamento igual ao da rodada anterior. Com PASS: `git tag fasenn-NN-validada` e envio do ramo e da tag ao GitHub.
5. Atualizar este documento e o CHANGELOG; o README e a arquitetura quando a etapa os afeta.

| Armadilha | Como evitar |
| --- | --- |
| `COUPLER_ROOT` definido depois do `setenv` (liga as bibliotecas da produção) | defini-lo antes; o `prepara` acusa |
| `git am` sem `make` (a rodada valida o binário anterior) | `make` depois do `git am`; o `prepara` recusa executável mais antigo que o último commit em `src/` ou no `Makefile`, e fontes com mudanças fora de commit |
| `source setenv ... \| grep` (`ESMFMKFILE` indefinido) | redirecionar a saída para arquivo |
| blocos longos colados no terminal | um comando por vez |
| FMA ligada (diferença no último bit) | `FP_CONTRACT=off`, o padrão |
| Python 3.6 da Jaci | scripts de `tools/dev/` sem recursos do 3.7 e com UTF-8 explícito |
| atributos NetCDF mudados ("só metadados") | não reprova; conferir com `ncdump -h` |

## 6. Decisões em aberto e defeitos conhecidos

**Foco atual (decisão do GT, out/2026).** O esforço se concentra nos componentes de produção: MONAN-A (ATM), MOM6 com SIS2 (OCN) e SIS2 dinâmico (ICE). Os modos DOCN e DATM são mantidos (não serão removidos) e serão validados em momento oportuno; até lá, continuam compilados e conferidos pelos testes locais. Problemas conhecidos desses modos: o DOCN com o contorno direto para na inicialização (o MONAN-A importa `Sx_tsfc`, `Sf_albedo` e `Sx_omask`, que o DOCN não exporta); a combinação DOCN com contorno pelo mediador nunca foi executada; o DATM está no mapa, mas o driver não o registra. Desde a R-FASE13-01, essas combinações são aceitas com aviso no início da rodada, e as que nunca funcionam (MOM6 com contorno direto, SIS2 com DOCN) são recusadas na leitura; a regra está só na tabela `COUPLER_MODES` (`src/shared/coupler_config.F90`).

Nenhum foi corrigido porque todos mudariam resultados ou comportamento; cada um, se decidido, vira uma etapa própria da fase 10.

**Decisões que abrem a fase 14.** A fase 14 (validação do DOCN e do DATM, no plano da NTC de análise da arquitetura, v5, capítulo 10) começa quando o GT decidir:

| Decisão | Opções |
| --- | --- |
| quando validar o DOCN e o DATM | data da janela na Jaci; cada modo pede rodada de referência própria (linha de base nova) |
| DOCN com contorno direto | exportar os três campos que faltam (`Sx_tsfc`, `Sf_albedo`, `Sx_omask`) ou recusar a combinação em `COUPLER_MODES` |
| grade do OISST no mediador | manter o centro sem a meia célula ou corrigir (muda o campo do DOCN) |
| época do arquivo JRA55 (DATM) | 01:30 ou 00:00 |
| DATM no driver | registrá-lo (com a correção de `ReadJRAFieldInterp`) ou retirá-lo do mapa |
| metadados dos diagnósticos | unificar pelo dicionário (`FIELDS`) os textos da importação do MONAN-A e do DOCN (tabela abaixo) |

**Etapas 31 e 32 (feitas depois do fechamento, a pedido do Daniel, out/2026).** R-FASE13-31 (`fase13-31-validada`): a física do mediador acessa os campos internos pela posição em `MED_FIELDS` (`fluxes%p(F_TAUX)%a`), e a associação e a zeragem a cada passo são laços sobre a tabela; um campo calculado no mediador passa de 9 para 5 lugares. R-FASE13-32 (`fase13-32-validada`): os campos que o mapa leva do oceano à malha de fluxo pela rota `ocn2atm` (`GROUP_OCN2ATM`) são interpolados num laço sobre o mapa. Ficou de fora o repasse da atmosfera para o oceano sem cálculo: os campos do MONAN-A chegam com o sufixo `_mpas` e passam pela reunião dos blocos do MPAS (`get_atm_forcing`, `med_flux`) antes da física, e torná-lo genérico pede reorganizar essa leitura, numa etapa própria, quando houver um campo assim. Procedimentos em [`arquitetura-acoplamento.md`](arquitetura-acoplamento.md), seção 4.

| Item | Situação |
| --- | --- |
| escolhas da arquitetura (exportar na malha de fluxo, `redist` nos conectores, `mpassit` no cap atmosférico, OISST por rota, regra única de índice) | [`arquitetura-acoplamento.md`](arquitetura-acoplamento.md), seção 7 |
| DATM | está no mapa, mas o driver não o registra; com `atm_model = 'datm'` a conferência para a rodada. Registrar ou retirar. A época do arquivo JRA55 (01:30 ou 00:00) também está em aberto |
| `u_star` sobre o gelo | o mediador não envia; `is%aib%u_star` é sempre zero no cap do SIS2 |
| fração de gelo sem o SIS2 | o mediador procura `Si_ifrac` que não anuncia; a fração sai do OISST ou do limiar de SST (`med_ocean`) |
| `Foxx_sen` e `Fioi_sen` | `standard_name` diz "para cima", mas o cálculo é positivo para a superfície (só metadados) |
| grade do OISST no mediador | centro da célula sem a meia célula em longitude (`ORIGIN_EAST0_CORNER`); suaviza o campo do DOCN |
| `ReadJRAFieldInterp` (DATM) | mesma falha que a R-FASE13-03 corrigiu no DOCN: só o PET 0 sabe que a leitura falhou; corrigir quando o DATM for validado |
| `mpi_f08` | opcional; sem ganho de desempenho, fora da sequência |
| temperatura sobre o gelo importada pelo MONAN-A | `fill_invalid_sst` (`mpas_adapter.F90`) trata `Sx_tsfc` abaixo de 270 K como inválida e a troca por um valor que só depende da latitude (de `sst_default` no equador a 271,35 K no polo; cerca de 274 K a 80°). `Sx_tsfc` é a temperatura composta de água e gelo, e o gelo frio passa desse limite. Medido na Jaci na `ACOP60-T05C-P0512` (último horário, mais de 90 % de gelo, 75° a 85° N): o mediador envia mediana de 261,3 K, com 81 % das caixas abaixo de 270 K; a atmosfera importa mediana de 273,6 K, nenhuma abaixo de 270 K. Efeito na física não medido: a injeção só ocorre onde `xland` > 1,5. Corrigir pode mudar resultados e pede linha de base nova. Antes de baixar o limite, ver por que `Sx_tsfc` chega a 180,5 K, perto do piso de 180 K de `export_si_tskin`. Registrado sem correção por decisão do Daniel (02/01/2027) |
| resolução dos diagnósticos da atmosfera | `monan_export_*.nc` e `monan2_import_*.nc` usam `grid_res_deg` (`&nuopc_netcdf`, 1°), e não `exchange_res_deg`: com a troca em 0,5°, continuam em 1° (conferido na Jaci), e só o `mom6_import_*.nc` acompanha. Além disso, cada célula é espalhada por pelo menos 3 × 3 caixas (`CELL_HALF`, pensado para 120 km), o que suaviza o campo; mudar só `grid_res_deg` não resolve. No `monan_export`, os atributos `grid_resolution` e `interp_method` são textos fixos, e o horário é o do início do passo, embora os campos sejam do fim. O `mom6_import` é gravado antes da rota `atm2ocn`: não mostra a média conservativa nem a correção da costa. Só diagnóstico: não afeta os campos trocados. Registrado sem correção por decisão do Daniel (02/01/2027) |
| atributos dos diagnósticos NetCDF | o mediador e a exportação do MONAN-A usam o dicionário (`FIELDS`, R-FASE13-16); a importação do MONAN-A (`monan2_import_*.nc`) e o DOCN (`docn_import_*.nc`) têm textos próprios. Diferenças: `long_name` de `So_t`, `Si_ifrac`, `Sf_zorl`, `So_u`, `So_v` e `Sf_albedo` ("importada pelo MPAS"; no DOCN, "SST interpolada (OISST→NUOPC)" e as correntes); `standard_name` de `So_u` e `So_v` sem o prefixo `surface_` na importação do MONAN-A e ausente no DOCN; unidade das correntes `m/s` no DOCN (`m s-1` no dicionário). Unificar muda só metadados; decisão do GT |

## 7. Integração ao `develop`

Feita em 07/10/2026, na Jaci, com o `develop` sem mudanças desde `ea10fb6`. O commit de integração é `e2b322d` ("Integra a refatoracao (fases 1 a 13) ao develop", criado com `--no-ff`); o código do `develop` ficou idêntico ao da tag `fase13-32-validada` (`git diff fase13-32-validada develop --stat` vazio), sem rodada nova.

| Tag | Aponta para | Uso |
| --- | --- | --- |
| `develop-antes-da-refatoração` | `ea10fb6`, o `develop` antes da integração | ponto de retorno |
| `refatoracao-integrada` | `e2b322d`, o commit de integração | marca da integração |

**Como desfazer, se a equipe decidir.** Com o `develop` já em uso, reverter o commit de integração, mantendo o lado do `develop` original; o histórico fica, e o `refactor/principal` e as tags `faseN-NN-validada` não mudam:

| Passo | Comando | O que conferir |
| --- | --- | --- |
| 1 | `git checkout develop` | |
| 2 | `git pull --ff-only origin develop` | |
| 3 | `git revert -m 1 e2b322d` | um commit novo que desfaz a integração |
| 4 | `git diff develop-antes-da-refatoração develop --stat` | vazio |
| 5 | `git push origin develop` | |

Para integrar de novo depois de um revert, reverter o revert (`git revert <commit do revert>`): um segundo `git merge refactor/principal` não traria nada, porque o git considera esses commits já integrados.

**Como o trabalho continua.** As etapas seguintes partem do `develop` integrado. Na Jaci, `git checkout refactor/principal` e `git merge --ff-only develop` deixam o ramo de trabalho igual ao `develop` (só avança, sem commit novo); os patches seguintes são aplicados nele com `git am`, validados como antes e levados ao `develop` com `git checkout develop` e `git merge --ff-only refactor/principal`.

## 8. Para retomar

Basta o ramo `refactor/principal` e a descrição do que fazer. Documentos: este, [`arquitetura-acoplamento.md`](arquitetura-acoplamento.md), [`CHANGELOG.md`](CHANGELOG.md), [`conferencias-locais.md`](conferencias-locais.md) e [`roteiro-codigo-limpo.md`](roteiro-codigo-limpo.md). O RPQ e as notas técnicas ficam fora do repositório, em PDF e LaTeX.

Ambiente local (Ubuntu 24.04, sem as bibliotecas dos modelos; o ESMF leva cerca de 40 minutos para compilar):

```bash
apt-get install -y gfortran g++ make git python3 openmpi-bin libopenmpi-dev libnetcdff-dev netcdf-bin
git clone --depth 1 --branch v8.9.1 https://github.com/esmf-org/esmf.git $HOME/esmf
export ESMF_DIR=$HOME/esmf ESMF_COMPILER=gfortran ESMF_COMM=mpich ESMF_NETCDF=nc-config ESMF_BOPT=O ESMF_PIO=OFF ESMF_INSTALL_PREFIX=$HOME/esmf-install
cd $HOME/esmf && make -j2 lib && make install
export ESMFMKFILE=$HOME/esmf-install/lib/libO/Linux.gfortran.64.mpich.default/esmf.mk
export MPIRUN="mpirun.openmpi --allow-run-as-root --oversubscribe"
git clone --branch develop https://github.com/GTA-DIMNT-CPTEC/MONAN-Coupler.git
cd MONAN-Coupler && tools/dev/confere-tudo.bash HEAD
```

## 9. Benchmark do acoplamento (dezembro de 2026)

Trabalho à parte da refatoração, no fork `dmassaru/MONAN-Coupler` (ramo `develop`), para medir o custo de incluir um modelo de dinâmica de vegetação. Ainda não foi levado ao `develop` do repositório do GT.

| Item | Situação |
| --- | --- |
| regiões de tempo no perfil do ESMF (`src/shared/coupler_trace.F90`) | no mediador e no cap da atmosfera; PASS contra a BENCH-REF-7f89d92 |
| componente sintético de vegetação (`VEG`, `&nuopc_veg`) | desligado por padrão; PASS com ele desligado e com 20 campos em cada sentido (152 PETs, 25/12/2026); PASS com 20 campos também com 164 PETs (26/12/2026) |
| divisão de PETs | resultados principais com 128 + 32 + 4 (164), que equilibra atmosfera e oceano; os de 152 ficam como referência |
| C0 e C1, custo base | medidos, três rodadas de cada, com 164 e com 152 PETs |
| C2, vegetação sintética | medido, uma rodada de cada um dos dez experimentos, com 164 e com 152 PETs; seis rodadas repetidas em 01/01/2027 com a exportação otimizada do cap: 6 campos custam 0,3 s por dia a cada 3600 s e 1,9 s a cada 600 s. A 60 km, com troca em 0,5° e 512 PETs: 0,4 s a cada 3600 s e 4,5 s a cada 300 s com a troca agrupada no cap; eram 2,3 e 29,5 s (`escala-mpas/README.md`, seção 6.4) |
| janela operacional | 2 horas e 30 nós, com o MONAN a 60 km: estimativa de 27 a 39 dias simulados com 656 PETs; atmosfera e cap medidos, oceano estimado (README do benchmark, seção 10.4); faltam a grade do MOM6 e do SIS2 e o prazo de previsão |
| grade de troca configurável | `exchange_res_deg` (`&nuopc_atm`), 1° por padrão, validada bit a bit na Jaci a 120 e a 60 km. Para 60 km, adotada a troca em 0,5° com a rota `atm2ocn` conservativa (linha de base `ACOP60-T05C-P0512`) |
| onde pôr a vegetação | direção preliminar: de hora em hora, o custo da troca é pequeno. A 60 km com 1024 PETs, trocar a cada 300 s custa 21 % da atmosfera (1,8 % de hora em hora) e favorece o núcleo para processos rápidos. Com menos PETs, a troca a cada passo custa 2,5 % da atmosfera a 120 km e 3,6 % a 60 km com 512 PETs (eram 23 % antes da troca agrupada). Para processos rápidos pesam o ciclo de atraso e o intervalo de troca: falta à vegetação um intervalo de troca próprio, menor que o do oceano. A vegetação no núcleo não foi medida (README do benchmark, seção 11) |
| modelo real de vegetação | ainda não definido |

Método e resultados em [`../tools/benchmark/custo-base/README.md`](../tools/benchmark/custo-base/README.md). Instalação na Jaci: `/p/projetos/gta/daniel.massaru/bench-acoplamento/Coupler-Install/MONAN-Coupler`.
