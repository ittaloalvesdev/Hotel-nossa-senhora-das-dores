-- Hotel Nossa Senhora das Dores — banco de dados (Supabase / Postgres)

-- Perfis da equipe: um por usuário do Supabase Auth
create table if not exists public.perfis (
  id uuid primary key references auth.users(id) on delete cascade,
  nome text not null default '',
  funcao text not null default 'pendente' check (funcao in ('gerente','recepcao','governanca','pendente')),
  funcao_pedida text not null default 'recepcao',
  ativo boolean not null default true,
  criado timestamptz not null default now()
);

-- Função atual do usuário logado (null se não aprovado ou suspenso)
create or replace function public.minha_funcao() returns text
language sql stable security definer set search_path = public as $$
  select funcao from public.perfis where id = auth.uid() and ativo and funcao <> 'pendente'
$$;

-- Ao criar conta: o primeiro usuário vira gerente; os demais ficam aguardando aprovação
create or replace function public.novo_usuario() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into public.perfis (id, nome, funcao, funcao_pedida)
  values (
    new.id,
    coalesce(new.raw_user_meta_data->>'nome', ''),
    case when not exists (select 1 from public.perfis) then 'gerente' else 'pendente' end,
    coalesce(new.raw_user_meta_data->>'funcao', 'recepcao')
  );
  return new;
end $$;
drop trigger if exists ao_criar_usuario on auth.users;
create trigger ao_criar_usuario after insert on auth.users for each row execute function public.novo_usuario();

-- Coleções do sistema (cada registro guarda seus campos em "data")
do $$
declare t text;
begin
  foreach t in array array['quartos','hospedes','reservas','lancamentos','atividades'] loop
    execute format('create table if not exists public.%I (
      id text primary key,
      data jsonb not null,
      atualizado timestamptz not null default now(),
      atualizado_por uuid default auth.uid()
    )', t);
    execute format('alter table public.%I enable row level security', t);
  end loop;
end $$;
create index if not exists atividades_quando on public.atividades ((data->>'quando') desc);

alter table public.perfis enable row level security;

-- Perfis: cada um vê o próprio; a gerência vê e altera todos
create policy perfis_ver on public.perfis for select to authenticated using (id = auth.uid() or public.minha_funcao() = 'gerente');
create policy perfis_gerir on public.perfis for update to authenticated using (public.minha_funcao() = 'gerente') with check (public.minha_funcao() = 'gerente');

-- Quartos: toda a equipe vê e muda a situação; só a gerência cria e exclui
create policy quartos_ver on public.quartos for select to authenticated using (public.minha_funcao() is not null);
create policy quartos_mudar on public.quartos for update to authenticated using (public.minha_funcao() is not null) with check (public.minha_funcao() is not null);
create policy quartos_criar on public.quartos for insert to authenticated with check (public.minha_funcao() = 'gerente');
create policy quartos_excluir on public.quartos for delete to authenticated using (public.minha_funcao() = 'gerente');

-- Hóspedes e reservas: gerência e recepção (a governança só lê, para ver quem está no quarto)
create policy hospedes_ver on public.hospedes for select to authenticated using (public.minha_funcao() is not null);
create policy hospedes_criar on public.hospedes for insert to authenticated with check (public.minha_funcao() in ('gerente','recepcao'));
create policy hospedes_mudar on public.hospedes for update to authenticated using (public.minha_funcao() in ('gerente','recepcao')) with check (public.minha_funcao() in ('gerente','recepcao'));
create policy hospedes_excluir on public.hospedes for delete to authenticated using (public.minha_funcao() = 'gerente');
create policy reservas_ver on public.reservas for select to authenticated using (public.minha_funcao() is not null);
create policy reservas_criar on public.reservas for insert to authenticated with check (public.minha_funcao() in ('gerente','recepcao'));
create policy reservas_mudar on public.reservas for update to authenticated using (public.minha_funcao() in ('gerente','recepcao')) with check (public.minha_funcao() in ('gerente','recepcao'));
create policy reservas_excluir on public.reservas for delete to authenticated using (public.minha_funcao() = 'gerente');

-- Financeiro: só a gerência vê; a recepção pode lançar o recebimento do check-out
create policy lanc_ver on public.lancamentos for select to authenticated using (public.minha_funcao() = 'gerente');
create policy lanc_criar on public.lancamentos for insert to authenticated with check (public.minha_funcao() in ('gerente','recepcao'));
create policy lanc_mudar on public.lancamentos for update to authenticated using (public.minha_funcao() = 'gerente') with check (public.minha_funcao() = 'gerente');
create policy lanc_excluir on public.lancamentos for delete to authenticated using (public.minha_funcao() = 'gerente');

-- Atividades: quem está na equipe registra (em seu próprio nome); gerência e recepção leem
create policy ativ_ver on public.atividades for select to authenticated using (public.minha_funcao() in ('gerente','recepcao'));
create policy ativ_criar on public.atividades for insert to authenticated with check (public.minha_funcao() is not null and atualizado_por = auth.uid());

-- Atualizações em tempo real
alter publication supabase_realtime add table public.quartos, public.hospedes, public.reservas, public.lancamentos, public.atividades, public.perfis;

-- 36 quartos iniciais (3 andares x 12) — ajuste no sistema se precisar
insert into public.quartos (id, data)
select 'q' || (a*100+i), jsonb_build_object(
  'numero', (a*100+i)::text, 'andar', a::text,
  'tipo', (array['Casal','Casal','Casal','Casal','Duplo','Duplo','Duplo','Duplo','Triplo','Triplo','Família','Suíte'])[i],
  'capacidade', (array[2,2,2,2,2,2,2,2,3,3,4,2])[i],
  'diaria', (array[180,180,180,180,190,190,190,190,240,240,290,320])[i],
  'status', 'livre', 'obs', '')
from generate_series(1,3) a, generate_series(1,12) i
on conflict (id) do nothing;

-- Restringe quem pode chamar as funções internas
revoke execute on function public.novo_usuario() from public, anon, authenticated;
revoke execute on function public.minha_funcao() from public, anon;
grant execute on function public.minha_funcao() to authenticated;

-- Numeração real (16/12/2026): quartos 1 a 36 — térreo 1–19, 1º andar 20–23, 2º andar 24–36
delete from public.quartos where not exists (select 1 from public.reservas r where r.data->>'quartoId' = quartos.id);
insert into public.quartos (id, data)
select 'q' || n, jsonb_build_object('numero', n::text,
  'andar', case when n <= 19 then '0' when n <= 23 then '1' else '2' end,
  'tipo', 'Casal', 'capacidade', 2, 'diaria', 180, 'status', 'livre', 'obs', '')
from generate_series(1,36) n
on conflict (id) do nothing;

-- Lembretes: registro de mensagens enviadas aos hóspedes (romarias, aniversários, datas festivas)
create table if not exists public.envios (
  id text primary key,
  data jsonb not null,
  atualizado timestamptz not null default now(),
  atualizado_por uuid default auth.uid()
);
alter table public.envios enable row level security;
create policy envios_ver on public.envios for select to authenticated using (public.minha_funcao() in ('gerente','recepcao'));
create policy envios_criar on public.envios for insert to authenticated with check (public.minha_funcao() in ('gerente','recepcao'));
create policy envios_mudar on public.envios for update to authenticated using (public.minha_funcao() in ('gerente','recepcao')) with check (public.minha_funcao() in ('gerente','recepcao'));
create policy envios_excluir on public.envios for delete to authenticated using (public.minha_funcao() in ('gerente','recepcao'));
alter publication supabase_realtime add table public.envios;

-- Recibos (numeração automática) e configurações do hotel
create table if not exists public.recibos (
  id text primary key,
  numero bigint generated by default as identity unique,
  data jsonb not null,
  atualizado timestamptz not null default now(),
  atualizado_por uuid default auth.uid()
);
alter table public.recibos enable row level security;
create policy recibos_ver on public.recibos for select to authenticated using (public.minha_funcao() in ('gerente','recepcao'));
create policy recibos_criar on public.recibos for insert to authenticated with check (public.minha_funcao() in ('gerente','recepcao'));
create policy recibos_mudar on public.recibos for update to authenticated using (public.minha_funcao() = 'gerente') with check (public.minha_funcao() = 'gerente');
create policy recibos_excluir on public.recibos for delete to authenticated using (public.minha_funcao() = 'gerente');
create table if not exists public.config (
  id text primary key,
  data jsonb not null,
  atualizado timestamptz not null default now(),
  atualizado_por uuid default auth.uid()
);
alter table public.config enable row level security;
create policy config_ver on public.config for select to authenticated using (public.minha_funcao() is not null);
create policy config_criar on public.config for insert to authenticated with check (public.minha_funcao() = 'gerente');
create policy config_mudar on public.config for update to authenticated using (public.minha_funcao() = 'gerente') with check (public.minha_funcao() = 'gerente');
alter publication supabase_realtime add table public.recibos, public.config;

-- RH: funcionários e pagamentos (somente gerência)
do $$
declare t text;
begin
  foreach t in array array['funcionarios','pagamentos'] loop
    execute format('create table if not exists public.%I (id text primary key, data jsonb not null, atualizado timestamptz not null default now(), atualizado_por uuid default auth.uid())', t);
    execute format('alter table public.%I enable row level security', t);
    execute format('create policy %I on public.%I for all to authenticated using (public.minha_funcao() = ''gerente'') with check (public.minha_funcao() = ''gerente'')', t || '_gerencia', t);
  end loop;
end $$;
alter publication supabase_realtime add table public.funcionarios, public.pagamentos;
-- Capacidades reais dos quartos aplicadas em 17/12/2026 (quarto 1 indisponível)

-- Cadastros enviados pelo cliente em /cadastro: ver a migração "cadastros_pelo_link" no Supabase.
-- Tabela public.cadastros (leitura e exclusão: gerente e recepção) e função public.receber_cadastro(jsonb), única porta de entrada do público.
