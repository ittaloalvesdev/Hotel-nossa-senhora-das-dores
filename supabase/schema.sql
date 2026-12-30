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

-- Cadastros enviados pelo cliente em /checkin: ver a migração "cadastros_pelo_link" no Supabase.
-- Festas: pacote fechado por pessoa. A reserva que encosta na festa prende o quarto o período inteiro.
create or replace function public.festas_do_hotel() returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce((select case when jsonb_typeof(data->'festas')='array' then data->'festas' end from public.config where id='hotel'),
    '[{"nome":"Romaria das Candeias","ini":"01-25","fim":"02-02","valor":400},{"nome":"Festa de Nossa Senhora das Dores","ini":"09-10","fim":"09-15","valor":400},{"nome":"Romaria de Finados","ini":"10-28","fim":"11-02","valor":400}]'::jsonb);
$$;
-- Período que a reserva ocupa de verdade (ini, fim), valor do pacote por pessoa (null fora de festa) e noites fora da festa
create or replace function public.bloco_festa(e date, s date, out ini date, out fim date, out valor numeric, out fora int)
language sql stable security definer set search_path = '' as $$
  with f as (
    select (y||'-'||(x->>'ini'))::date i, ((case when x->>'fim' < x->>'ini' then y+1 else y end)||'-'||(x->>'fim'))::date z, (x->>'valor')::numeric v
      from jsonb_array_elements(public.festas_do_hotel()) x, generate_series(extract(year from e)::int-1, extract(year from s)::int) y)
  select least(e,min(i)), greatest(s,max(z)), sum(v), greatest(0,(s-e)-coalesce(sum(least(s,z)-greatest(e,i)),0))::int from f where i < s and z > e;
$$;
revoke execute on function public.festas_do_hotel(), public.bloco_festa(date,date) from public, anon, authenticated;
-- Valores mostrados no formulário público
create or replace function public.valores_publicos() returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('pessoa',coalesce((select nullif(data->>'valorPessoa','')::numeric from public.config where id='hotel'),70),
    'sinal',coalesce((select nullif(data->>'sinal','')::numeric from public.config where id='hotel'),30),'festas',public.festas_do_hotel());
$$;

-- Dados da estadia para quem tem o link pessoal (campo ck da reserva, código aleatório). Devolve null se o código não vale mais.
create or replace function public.ver_estadia(k text) returns jsonb
language sql stable security definer set search_path = '' as $$
  with l as (
    select r.data d, z.data->>'numero' num, z.data->>'andar' andar, h.data hd
      from public.reservas r join public.quartos z on z.id = r.data->>'quartoId' join public.hospedes h on h.id = r.data->>'hospedeId'
     where length(coalesce(k,'')) between 24 and 64 and r.data->>'ck' = k and r.data->>'status' in ('confirmada','hospedado')
       and r.data->>'saida' >= ((now() at time zone 'America/Fortaleza')::date)::text
  ), t as (
    select min(coalesce(d->>'quem',hd->>'nome')) nome, min(case when d ? 'quem' then '' else hd->>'cidade' end) cidade, bool_or(coalesce(hd->>'telefone','')<>'') tel, bool_or(coalesce(hd->>'documento','')<>'') doc, bool_or(coalesce(hd->>'nascimento','')<>'') nasc,
      min(d->>'entrada') entrada, max(d->>'saida') saida, sum(coalesce(nullif(d->>'hospedes','')::int,1)) pessoas,
      sum(coalesce(nullif(d->>'fechado','')::numeric,((d->>'saida')::date-(d->>'entrada')::date)*coalesce(nullif(d->>'diaria','')::numeric,0))) total, bool_or(coalesce(d->>'fechado','')<>'') pacote, sum(coalesce(nullif(d->>'pago','')::numeric,0)) pago,
      bool_and(d ? 'precheckin') feito, bool_or(d ? 'online') online,
      jsonb_agg(jsonb_build_object('num',num,'andar',andar) order by nullif(regexp_replace(num,'\D','','g'),'')::int) quartos
    from l having count(*) > 0)
  select to_jsonb(t) || jsonb_build_object('pct',(public.valores_publicos()->>'sinal')::numeric,
    'sinal',greatest(0,round(t.total*(public.valores_publicos()->>'sinal')::numeric/100,2)-t.pago)) from t;
$$;
revoke execute on function public.ver_estadia(text) from public;
grant execute on function public.ver_estadia(text) to anon, authenticated;

-- Check-in online: o cliente (sem login) envia os dados e a reserva entra direto na plataforma, sem sinal pago.
-- Já tem reserva nessas datas (mesmo telefone): só completa o cadastro. Sem vaga ou grupo grande: cai em cadastros para o hotel resolver.
create or replace function public.fazer_checkin(d jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_nome text := btrim(regexp_replace(coalesce(d->>'nome',''),'\s+',' ','g')); v_tel text := regexp_replace(coalesce(d->>'telefone',''),'\D','','g');
  v_doc text := left(regexp_replace(coalesce(d->>'documento',''),'[^0-9A-Za-z]','','g'),20); v_cid text := left(btrim(coalesce(d->>'cidade','')),80);
  v_nas text := coalesce(d->>'nascimento',''); v_obs text := left(btrim(coalesce(d->>'obs','')),400); v_ter boolean := coalesce(d->>'terreo','')<>'';
  v_ent date; v_sai date; v_pes int; v_hoje date := (now() at time zone 'America/Fortaleza')::date; v_agora text := to_char(now() at time zone 'America/Fortaleza','YYYY-MM-DD"T"HH24:MI:SS');
  v_val jsonb := public.valores_publicos(); v_pp numeric; v_hid text; v_h jsonb; v_novo jsonb; v_n int; v_ids text[] := '{}'; v_ps int[] := '{}'; v_resta int; q record; v_grupo text; i int; v_total numeric; v_sinal numeric; v_nums text[] := '{}'; v_fora boolean := false; v_ck text := coalesce(d->>'r',''); v_b record; v_un numeric;
begin
  if coalesce(d->>'site','') <> '' then return jsonb_build_object('tipo','analise'); end if;
  if length(v_nome) not between 3 and 120 then raise exception 'nome'; end if;
  if v_nas !~ '^(19|20)\d{2}-\d{2}-\d{2}$' then v_nas := ''; end if;

  -- link pessoal: a reserva já existe, só completa os dados e mostra a estadia
  if v_ck <> '' then
    if public.ver_estadia(v_ck) is null then raise exception 'link'; end if;
    select r.data->>'hospedeId' into v_hid from public.reservas r where r.data->>'ck' = v_ck and r.data->>'status' in ('confirmada','hospedado') limit 1;
    if length(v_tel) in (12,13) and left(v_tel,2)='55' then v_tel := substr(v_tel,3); end if;
    if length(v_tel) not between 10 and 11 then v_tel := ''; end if;
    update public.hospedes h set data = h.data || jsonb_strip_nulls(jsonb_build_object('nome',v_nome,'documento',nullif(v_doc,''),'nascimento',nullif(v_nas,''),'cidade',nullif(v_cid,''),
      'telefone',case when coalesce(h.data->>'telefone','')='' then nullif(v_tel,'') end)), atualizado = now() where h.id = v_hid;
    update public.reservas r set data = r.data || jsonb_build_object('precheckin',v_agora,'obs',left(btrim(concat_ws(' ',nullif(r.data->>'obs',''),nullif(v_obs,''))),800)), atualizado = now()
     where r.data->>'ck' = v_ck and r.data->>'status' in ('confirmada','hospedado') and not (r.data ? 'precheckin');
    if found then insert into public.atividades(id,data) values (replace(gen_random_uuid()::text,'-',''),jsonb_build_object('quando',v_agora,'por',null,'nome','Link de check-in','texto','Check-in online de '||v_nome)); end if;
    return jsonb_build_object('tipo','checkin','estadia',public.ver_estadia(v_ck));
  end if;

  if length(v_tel) not between 10 and 13 then raise exception 'telefone'; end if;
  if length(v_tel) in (12,13) and left(v_tel,2)='55' then v_tel := substr(v_tel,3); end if;
  begin v_ent := (d->>'entrada')::date; v_sai := (d->>'saida')::date; exception when others then raise exception 'datas'; end;
  if v_ent is null or v_sai is null or v_ent < v_hoje or v_sai <= v_ent or v_sai > v_ent + 60 or v_ent > v_hoje + 550 then raise exception 'datas'; end if;
  if v_nas !~ '^(19|20)\d{2}-\d{2}-\d{2}$' then v_nas := ''; end if;
  if coalesce(d->>'pessoas','') !~ '^\d{1,3}$' then raise exception 'pessoas'; end if;
  v_pes := greatest(1,least(200,(d->>'pessoas')::int)); v_n := v_sai - v_ent; v_pp := (v_val->>'pessoa')::numeric;
  if v_ter then v_obs := btrim('Pediu quarto no térreo. '||v_obs); end if;

  perform pg_advisory_xact_lock(560088);
  if (select count(*) from public.atividades where atualizado > now() - interval '1 hour' and data->>'nome'='Link de check-in')
     + (select count(*) from public.cadastros where atualizado > now() - interval '1 hour') >= 60 then raise exception 'limite'; end if;

  -- já tem reserva nessas datas?
  select r.data->>'hospedeId' into v_hid from public.reservas r join public.hospedes h on h.id = r.data->>'hospedeId'
   where r.data->>'status' in ('confirmada','hospedado') and (r.data->>'entrada') < v_sai::text and (r.data->>'saida') > v_ent::text
     and regexp_replace(regexp_replace(coalesce(h.data->>'telefone',''),'\D','','g'),'^55(?=\d{10,11}$)','') = v_tel limit 1;
  v_novo := jsonb_build_object('nome',v_nome,'telefone',v_tel,'documento',v_doc,'nascimento',v_nas,'cidade',v_cid);
  if v_hid is not null then
    update public.hospedes h set data = h.data || (select coalesce(jsonb_object_agg(e.key,e.value),'{}'::jsonb) from jsonb_each(v_novo) e where e.value <> '""'::jsonb and coalesce(h.data->>e.key,'')=''), atualizado = now() where h.id = v_hid;
    update public.reservas r set data = r.data || jsonb_build_object('precheckin',v_agora,'obs',left(btrim(concat_ws(' ',nullif(r.data->>'obs',''),nullif(v_obs,''))),800)), atualizado = now()
     where r.data->>'hospedeId' = v_hid and r.data->>'status' in ('confirmada','hospedado') and (r.data->>'entrada') < v_sai::text and (r.data->>'saida') > v_ent::text and not (r.data ? 'precheckin');
    if found then insert into public.atividades(id,data) values (replace(gen_random_uuid()::text,'-',''),jsonb_build_object('quando',v_agora,'por',null,'nome','Link de check-in','texto','Check-in online de '||v_nome)); end if;
    return jsonb_build_object('tipo','checkin');
  end if;

  select * into v_b from public.bloco_festa(v_ent,v_sai);
  v_un := case when v_b.valor is null then v_n*v_pp else v_b.valor + v_b.fora*v_pp end; -- por pessoa, na estadia toda
  -- separa os quartos: o menor que cabe todo mundo, ou os maiores até caber
  v_resta := v_pes;
  if v_pes <= 25 and (select count(*) from public.reservas r where r.data ? 'online' and r.data->>'status'='confirmada' and coalesce((r.data->>'pago')::numeric,0)=0 and (r.data->>'saida') > v_hoje::text) < 14 then
    while v_resta > 0 loop
      select z.id, (z.data->>'capacidade')::int cap, z.data->>'numero' num, coalesce(z.data->>'andar','')='0' terreo into q from public.quartos z
       where z.data->>'status' not in ('indisponivel','manutencao') and coalesce(z.data->>'capacidade','') ~ '^[1-9]\d*$' and not z.id = any(v_ids)
         and not exists (select 1 from public.reservas r cross join lateral public.bloco_festa((r.data->>'entrada')::date,(case when r.data->>'status'='hospedado' then greatest(r.data->>'saida',(v_hoje+1)::text) else r.data->>'saida' end)::date) b
           where r.data->>'quartoId' = z.id and r.data->>'status' in ('confirmada','hospedado') and b.ini < v_b.fim and b.fim > v_b.ini)
       order by (v_ter and coalesce(z.data->>'andar','')<>'0'), ((z.data->>'capacidade')::int >= v_resta) desc,
         case when (z.data->>'capacidade')::int >= v_resta then (z.data->>'capacidade')::int else -(z.data->>'capacidade')::int end, (coalesce(z.data->>'andar','')='0'), nullif(regexp_replace(z.data->>'numero','\D','','g'),'')::int limit 1;
      exit when not found;
      v_ids := v_ids || q.id; v_nums := v_nums || q.num; v_ps := v_ps || least(q.cap,v_resta); v_resta := v_resta - least(q.cap,v_resta); v_fora := v_fora or not q.terreo;
    end loop;
  end if;

  if v_resta > 0 then
    insert into public.cadastros(data) values (v_novo || jsonb_build_object('entrada',v_ent::text,'saida',v_sai::text,'pessoas',v_pes,'obs',v_obs,'criado',v_agora));
    return jsonb_build_object('tipo','analise');
  end if;
  if v_ter and v_fora then v_obs := 'ATENÇÃO: não havia térreo livre. '||v_obs; end if;

  select h.id into v_hid from public.hospedes h where regexp_replace(regexp_replace(coalesce(h.data->>'telefone',''),'\D','','g'),'^55(?=\d{10,11}$)','') = v_tel limit 1;
  if v_hid is null then
    v_hid := replace(gen_random_uuid()::text,'-','');
    insert into public.hospedes(id,data) values (v_hid, v_novo || jsonb_build_object('email','','obs','','criado',v_hoje::text));
  else
    select h.data into v_h from public.hospedes h where h.id = v_hid;
    if lower(v_h->>'nome') <> lower(v_nome) then v_obs := btrim('Quem preencheu: '||v_nome||'. '||v_obs); end if;
    update public.hospedes h set data = h.data || (select coalesce(jsonb_object_agg(e.key,e.value),'{}'::jsonb) from jsonb_each(v_novo) e where e.value <> '""'::jsonb and coalesce(h.data->>e.key,'')=''), atualizado = now() where h.id = v_hid;
  end if;
  v_ck := replace(gen_random_uuid()::text,'-','');
  v_grupo := case when cardinality(v_ids) > 1 then v_nome||' ('||cardinality(v_ids)||' quartos, '||to_char(v_ent,'DD/MM')||')' else '' end;
  for i in 1..cardinality(v_ids) loop
    insert into public.reservas(id,data) values (replace(gen_random_uuid()::text,'-',''), jsonb_build_object('status','confirmada','online',v_agora,'precheckin',v_agora,'hospedeId',v_hid,'quartoId',v_ids[i],'entrada',v_ent::text,'saida',v_sai::text,
      'hospedes',v_ps[i],'diaria',round(v_ps[i]*v_un/v_n,2),'pago',0,'obs',v_obs,'criado',v_hoje::text,'criadoPor',null,'grupo',v_grupo,'ck',v_ck,'quem',v_nome)
      || case when v_b.valor is null then '{}'::jsonb else jsonb_build_object('fechado',v_ps[i]*v_un,'pf',v_b.valor,'pp',v_pp) end);
  end loop;
  insert into public.atividades(id,data) values (replace(gen_random_uuid()::text,'-',''),jsonb_build_object('quando',v_agora,'por',null,'nome','Link de check-in','texto','Reserva de '||v_nome||' no quarto '||array_to_string(v_nums,', ')||' ('||to_char(v_ent,'DD/MM')||' a '||to_char(v_sai,'DD/MM')||'), falta o sinal'));
  v_total := v_pes*v_un; v_sinal := round(v_total*(v_val->>'sinal')::numeric/100,2);
  return jsonb_build_object('tipo','reserva','total',v_total,'sinal',v_sinal,'pct',(v_val->>'sinal')::numeric,'ck',v_ck,'estadia',public.ver_estadia(v_ck));
end $$;
revoke execute on function public.fazer_checkin(jsonb), public.valores_publicos() from public;
grant execute on function public.fazer_checkin(jsonb), public.valores_publicos() to anon, authenticated;

-- Orçamentos enviados pelo WhatsApp, esperando resposta do cliente (não ocupam quarto)
create table if not exists public.orcamentos (id text primary key, data jsonb not null, atualizado timestamptz not null default now(), atualizado_por uuid default auth.uid());
alter table public.orcamentos enable row level security;
-- ver, criar, mudar e excluir: gerente e recepcao (migração "orcamentos")
