# ERP E/Ads — SaaS de gestão para comércio e indústria

ERP multiempresa que projetei e desenvolvi sozinho, da arquitetura ao deploy. Ele está publicado em produção como demonstração em
**[erp.eadscodesign.com.br](https://erp.eadscodesign.com.br)**.

> O código-fonte completo é privado porque é o produto da minha empresa. Este repositório mostra a arquitetura, as decisões técnicas
> e trechos selecionados do código. Posso dar acesso ao repositório completo em processos seletivos.

## Em números

| | |
|---|---|
| Linhas de TypeScript | ~27.000 |
| Tabelas no banco | 80 modelos Prisma |
| Testes automatizados | 138 de integração/e2e (Postgres real) + 80 de domínio |
| Apps | API, backoffice web e PDV offline |
| Módulos de negócio | 12 |

## Arquitetura

```mermaid
flowchart LR
    PDV["PDV offline<br/>React + Vite + Dexie"] -->|sync idempotente| API
    WEB["Backoffice<br/>Next.js 14 + Tailwind"] --> API
    EXT["Sistemas externos"] -->|chave de API com escopos| API
    API["API<br/>NestJS + Prisma"] --> DB[("PostgreSQL<br/>Row-Level Security")]
    API -->|outbox| FISCAL["Fila fiscal<br/>NFC-e / NF-e"]
    API -->|webhooks HMAC| EXT
    API --> IA["IA (LLM)<br/>OCR de notas + relatórios"]
    API --> ASAAS["Cobrança<br/>Asaas"]
```

Monorepo com pnpm + Turborepo:

```
apps/
  api/      NestJS + Prisma — 12 módulos (vendas, PDV, estoque, financeiro, compras, produção, fiscal, relatórios, integrações, IA, plataforma, auth)
  web/      Backoffice em Next.js 14 + Tailwind
  pos/      PDV em React + Vite, funciona offline (IndexedDB)
packages/
  domain/   Regras de negócio puras, sem banco, com testes unitários
```

## Decisões técnicas que eu destaco

- **Multiempresa com Row-Level Security.** Cada tabela tem `tenant_id`. O isolamento é garantido pelo próprio PostgreSQL, não só pelo
  código: sem o tenant definido na transação, nenhuma linha aparece. Veja [`trechos/rls.sql`](trechos/rls.sql).
- **Regras de negócio puras e testadas.** Cálculos de dinheiro, parcelas, custos e impostos ficam em `packages/domain`, sem banco, com
  `decimal.js` para não perder centavos. Veja [`trechos/money.ts`](trechos/money.ts).
- **Um único ponto que mexe no estoque e no financeiro.** `InventoryService` e `FinanceService` são as únicas portas de entrada; os outros
  módulos passam por eles. Isso evita saldo inconsistente.
- **PDV offline-first.** O caixa continua vendendo sem internet e sincroniza depois. A sincronização é idempotente: reenviar a mesma
  venda não duplica nada.
- **Padrão outbox.** Notas fiscais e webhooks saem de uma fila gravada na mesma transação da venda, então nada se perde se um serviço externo cair.
- **Segurança.** JWT com rotação de refresh token, bloqueio após tentativas erradas, permissões por perfil (RBAC), webhooks assinados com HMAC.

## Funcionalidades

- **Vendas:** orçamento, aprovação com limite de crédito, reserva de estoque, faturamento com NF-e e contas a receber
- **PDV:** caixa offline, atalhos de teclado, cancelamento, trocas e devoluções
- **Compras:** pedidos, cotações, recebimento, importação do XML da NF-e, sugestão de compra
- **Indústria:** fichas técnicas versionadas, ordens de produção, apontamentos, MRP, custeio por absorção
- **Relatórios:** DRE mês a mês, curva ABC, giro de estoque, contas por atraso, exportação CSV
- **SaaS:** superadmin, planos com limites, marca por empresa, mensalidade via Asaas com aviso e bloqueio
- **IA:** leitura de notas de compra em PDF ou foto (OCR + LLM) e resumos automáticos de vendas por e-mail

## Infraestrutura

VPS Ubuntu com Docker Compose, Nginx como proxy reverso, HTTPS com Certbot e DNS configurado no Registro.br.

## Telas

<!-- Coloque aqui prints das telas: salve as imagens na pasta telas/ e troque os nomes abaixo -->
<!-- ![Painel](telas/painel.png) -->
<!-- ![PDV](telas/pdv.png) -->
<!-- ![Relatórios](telas/relatorios.png) -->

## Stack

TypeScript · Node.js · NestJS · Prisma · PostgreSQL · React · Next.js · Vite · Tailwind CSS · Dexie · Vitest · Docker · Nginx

---

Eduardo Assunção dos Santos · [LinkedIn](https://www.linkedin.com/in/eduardo-assun%C3%A7%C3%A3o-dos-santos-a100132b3/)
