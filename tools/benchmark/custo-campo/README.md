# Custo de um campo no cap da atmosfera

Com a troca em 0,5° e 512 PETs na atmosfera (60 km), cada campo de vegetação custou 9,7 ms por troca na ida (células para a grade) e 5,3 ms na volta. Com 1° e 128 PETs (120 km) foram 1,0 e 0,4 ms. Essas rodadas mudaram a grade, a malha e o número de PETs ao mesmo tempo e não separam as causas. Este teste separa.

`mede_campo` é um programa MPI pequeno, sem o MONAN-A e sem o oceano. Ele usa as rotinas reais do cap (`state_set_field_1d` e `state_get_field_1d`), com 163.842 células sintéticas quase uniformes, repartidas em blocos compactos. Mede três coisas:

1. as rotinas reais, um campo por vez;
2. cada etapa delas, refeita com as mesmas chamadas;
3. um protótipo (`troca_agrupada.F90`) que calcula uma única vez o que só depende da posição das células, junta os campos numa mensagem e entrega a cada PET só os pontos que ele usa. O programa confere que os valores são iguais aos do cap, bit a bit.

O protótipo serve só à medição: não faz parte do `esmApp`.

## Uso na Jaci

Com o ambiente de `run/setenv-gnu.bash` carregado:

```bash
bash tools/benchmark/custo-campo/roda.bash $REF/custo-campo      # compila e submete um job
python3 tools/benchmark/custo-campo/resume_custo_campo.py $REF/custo-campo/custo_campo.txt
```

O job usa 8 nós e no máximo 20 minutos. São dez rodadas: 1° e 0,5°, cada uma com 128, 256, 512 e 1024 PETs (128 por nó) e com 512 PETs a 64 por nó. Não é preciso recompilar o acoplador.

## Como ler

- **Efeito da grade:** mesma quantidade de PETs, 1° contra 0,5°.
- **Efeito do número de PETs:** mesma grade, de 128 a 1024.
- **Efeito da memória dividida no nó:** 512 PETs, 128 contra 64 por nó.
- **Preenchimento das caixas vazias:** etapa `ida_4_preencher`. O método muda com a grade: por passadas até 1°, pela caixa com célula mais próxima nas mais finas.

As células são sintéticas, e uma barreira alinha os PETs antes de cada medida. Por isso os tempos podem diferir dos do acoplado; a comparação com os 9,7 e 5,3 ms diz se o teste o representa.
