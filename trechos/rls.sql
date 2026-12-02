-- =====================================================================
-- Row Level Security: isolamento entre clientes (tenants).
-- Aplicado DEPOIS das migrations do Prisma, com o usuário dono (erp_owner):
--   pnpm --filter @eads/api db:rls
-- É idempotente: pode rodar de novo sempre que surgir uma tabela nova.
--
-- A aplicação conecta como erp_app e, no início de cada transação, executa
--   SELECT set_config('app.tenant_id', '<uuid>', true);
-- Sem essa configuração, nenhuma linha é visível nem gravável.
-- =====================================================================

DO $$
DECLARE
  t record;
BEGIN
  FOR t IN
    SELECT c.table_name
      FROM information_schema.columns c
      JOIN information_schema.tables tb
        ON tb.table_schema = c.table_schema AND tb.table_name = c.table_name
     WHERE c.table_schema = 'public'
       AND c.column_name = 'tenant_id'
       AND tb.table_type = 'BASE TABLE'
  LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t.table_name);
    -- FORCE: a política vale até para o dono da tabela (proteção extra).
    EXECUTE format('ALTER TABLE public.%I FORCE ROW LEVEL SECURITY', t.table_name);
    EXECUTE format('DROP POLICY IF EXISTS tenant_isolation ON public.%I', t.table_name);
    EXECUTE format(
      'CREATE POLICY tenant_isolation ON public.%I
         USING (tenant_id = NULLIF(current_setting(''app.tenant_id'', true), '''')::uuid)
         WITH CHECK (tenant_id = NULLIF(current_setting(''app.tenant_id'', true), '''')::uuid)',
      t.table_name);
  END LOOP;
END $$;

-- O dono (erp_owner) precisa enxergar tudo para rodar seed e manutenção.
-- Como usamos FORCE, damos a ele uma política de bypass explícita.
DO $$
DECLARE
  t record;
BEGIN
  FOR t IN
    SELECT c.table_name
      FROM information_schema.columns c
      JOIN information_schema.tables tb
        ON tb.table_schema = c.table_schema AND tb.table_name = c.table_name
     WHERE c.table_schema = 'public' AND c.column_name = 'tenant_id' AND tb.table_type = 'BASE TABLE'
  LOOP
    EXECUTE format('DROP POLICY IF EXISTS owner_bypass ON public.%I', t.table_name);
    EXECUTE format(
      'CREATE POLICY owner_bypass ON public.%I TO erp_owner USING (true) WITH CHECK (true)',
      t.table_name);
  END LOOP;
END $$;

-- Tabela de tenants: a aplicação só lê o próprio registro.
ALTER TABLE public.tenants ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS tenant_self ON public.tenants;
CREATE POLICY tenant_self ON public.tenants
  USING (id = NULLIF(current_setting('app.tenant_id', true), '')::uuid);
DROP POLICY IF EXISTS owner_bypass ON public.tenants;
CREATE POLICY owner_bypass ON public.tenants TO erp_owner USING (true) WITH CHECK (true);

-- Login: a aplicação ainda não sabe o tenant, e o RLS esconde a tabela tenants.
-- Esta função (executada com os direitos do dono) devolve SÓ o id de um tenant ativo
-- a partir do slug, sem expor mais nada.
CREATE OR REPLACE FUNCTION public.resolve_tenant(p_slug text)
RETURNS uuid
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $fn$
  SELECT id FROM public.tenants WHERE slug = lower(p_slug) AND active LIMIT 1
$fn$;
REVOKE ALL ON FUNCTION public.resolve_tenant(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.resolve_tenant(text) TO erp_app;

-- Worker do outbox: precisa ler eventos de TODOS os tenants (o RLS esconderia).
-- Esta função reserva um lote de eventos pendentes de um tipo e devolve id, tenant e payload.
-- O processamento de cada evento é feito depois DENTRO do tenant certo.
-- SKIP LOCKED permite vários workers sem pegar o mesmo evento.
CREATE OR REPLACE FUNCTION public.outbox_claim(p_type text, p_limit int)
RETURNS TABLE (id bigint, tenant_id uuid, payload jsonb, attempts int)
LANGUAGE sql
VOLATILE
SECURITY DEFINER
SET search_path = public
AS $fn$
  -- O Prisma grava DateTime em UTC em colunas "timestamp" (sem fuso): compare sempre em UTC,
  -- senão um servidor no fuso de Brasília enxerga os eventos 3 horas "no futuro".
  UPDATE public.outbox_events e
     SET attempts = e.attempts + 1,
         available_at = (now() AT TIME ZONE 'UTC') + make_interval(secs => LEAST(300, 5 * power(2, e.attempts)::int))
   WHERE e.id IN (
     SELECT o.id FROM public.outbox_events o
      WHERE o.type = p_type AND o.processed_at IS NULL AND o.available_at <= (now() AT TIME ZONE 'UTC')
      ORDER BY o.id
      LIMIT p_limit
      FOR UPDATE SKIP LOCKED)
  RETURNING e.id, e.tenant_id, e.payload, e.attempts
$fn$;
REVOKE ALL ON FUNCTION public.outbox_claim(text, int) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.outbox_claim(text, int) TO erp_app;

-- Garante as permissões do usuário da aplicação (caso as tabelas já existissem
-- antes do ALTER DEFAULT PRIVILEGES do init.sql).
GRANT USAGE ON SCHEMA public TO erp_app;
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO erp_app;
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA public TO erp_app;
-- O histórico de migrations não é da conta da aplicação (a tabela não existe quando
-- o banco foi criado com `prisma db push`, como nos testes).
DO $$
BEGIN
  IF to_regclass('public._prisma_migrations') IS NOT NULL THEN
    EXECUTE 'REVOKE ALL ON public._prisma_migrations FROM erp_app';
  END IF;
END $$;

-- Razão de estoque e auditoria são imutáveis para a aplicação.
REVOKE UPDATE, DELETE ON public.stock_movements FROM erp_app;
REVOKE UPDATE, DELETE ON public.audit_logs FROM erp_app;

-- Hub de integrações: o worker entrega eventos de TODOS os tenants. Esta função reserva um lote
-- de entregas vencidas (marca a próxima tentativa para daqui a 2 min, como trava) e devolve o
-- necessário para processar cada uma DENTRO do tenant certo.
CREATE OR REPLACE FUNCTION public.integration_claim(p_limit int)
RETURNS TABLE (id uuid, tenant_id uuid)
LANGUAGE sql
VOLATILE
SECURITY DEFINER
SET search_path = public
AS $fn$
  UPDATE public.integration_deliveries d
     SET next_attempt_at = (now() AT TIME ZONE 'UTC') + interval '2 minutes'
   WHERE d.id IN (
     SELECT x.id FROM public.integration_deliveries x
      WHERE x.status = 'PENDENTE' AND x.next_attempt_at <= (now() AT TIME ZONE 'UTC')
      ORDER BY x.next_attempt_at
      LIMIT p_limit
      FOR UPDATE SKIP LOCKED)
  RETURNING d.id, d.tenant_id
$fn$;
REVOKE ALL ON FUNCTION public.integration_claim(int) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.integration_claim(int) TO erp_app;

-- Chave de API de entrada: antes do login não se sabe o tenant. Devolve só o necessário para
-- conferir a chave (o hash é comparado na aplicação).
CREATE OR REPLACE FUNCTION public.integration_key_lookup(p_prefix text)
RETURNS TABLE (connection_id uuid, tenant_id uuid, api_key_hash text, scopes text[])
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $fn$
  SELECT c.id, c.tenant_id, c.api_key_hash, c.scopes
    FROM public.integration_connections c
    JOIN public.tenants t ON t.id = c.tenant_id AND t.active
   WHERE c.api_key_prefix = p_prefix AND c.active
   LIMIT 1
$fn$;
REVOKE ALL ON FUNCTION public.integration_key_lookup(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.integration_key_lookup(text) TO erp_app;


-- Plataforma (SaaS): situação da assinatura de uma empresa, consultada a cada requisição pelo
-- AuthGuard (a tabela tenants só mostra a própria linha e a requisição ainda não abriu transação).
CREATE OR REPLACE FUNCTION public.tenant_access(p_tenant uuid)
RETURNS text
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $fn$
  SELECT status::text FROM public.tenants WHERE id = p_tenant
$fn$;
REVOKE ALL ON FUNCTION public.tenant_access(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.tenant_access(uuid) TO erp_app;

-- Tabelas da plataforma sem tenant_id: o usuário da aplicação não lê nem grava.
-- Só o módulo da plataforma (conexão do dono, DATABASE_URL) acessa usuários da plataforma e avisos do gateway.
-- Planos: as empresas só leem (para mostrar o próprio plano e os limites).
REVOKE ALL ON public.platform_users FROM erp_app;
REVOKE ALL ON public.payment_events FROM erp_app;
REVOKE INSERT, UPDATE, DELETE ON public.plans FROM erp_app;
-- Faturas: a empresa só consulta; quem gera e baixa é a plataforma.
REVOKE INSERT, UPDATE, DELETE ON public.subscription_invoices FROM erp_app;
