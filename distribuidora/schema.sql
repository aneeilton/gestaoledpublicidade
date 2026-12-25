-- Gelada: gestão de distribuidora de bebidas (Supabase). Pode rodar de novo sem quebrar.
-- Papéis: 'dono' vê tudo; 'funcionario' vende, recebe e entrega, mas não vê custo, lucro nem despesas.
-- O app só LÊ as tabelas direto (RLS). Toda gravação passa pelas funções abaixo, que conferem o papel.

create table if not exists public.distri_equipe (
  user_id uuid primary key references auth.users(id) on delete restrict,
  nome text not null,
  usuario text not null unique,
  papel text not null default 'funcionario' check (papel in ('dono','funcionario')),
  ativo boolean not null default true,
  criado_em timestamptz not null default now()
);
create table if not exists public.distri_produtos (
  id uuid primary key default gen_random_uuid(),
  nome text not null,
  categoria text not null default 'Outros',
  un_por_cx int not null default 1 check (un_por_cx >= 1),
  preco_un numeric(12,2) not null default 0 check (preco_un >= 0),
  preco_cx numeric(12,2) not null default 0 check (preco_cx >= 0),
  estoque int not null default 0 check (estoque >= 0),   -- sempre em unidades
  minimo int not null default 0 check (minimo >= 0),     -- em unidades
  ativo boolean not null default true,
  criado_em timestamptz not null default now()
);
create table if not exists public.distri_custos (          -- só o dono lê
  produto_id uuid primary key references public.distri_produtos(id) on delete cascade,
  custo_un numeric(12,4) not null default 0 check (custo_un >= 0)
);
create table if not exists public.distri_clientes (
  id uuid primary key default gen_random_uuid(),
  nome text not null,
  telefone text,
  endereco text,
  limite numeric(12,2) check (limite >= 0),              -- vazio = sem limite de fiado
  cascos int not null default 0 check (cascos >= 0),     -- vasilhames emprestados
  ativo boolean not null default true,
  criado_em timestamptz not null default now()
);
create table if not exists public.distri_vendas (
  id uuid primary key,
  numero bigint generated always as identity,
  cliente_id uuid references public.distri_clientes(id),
  vendedor_id uuid not null references public.distri_equipe(user_id),
  pagamento text not null check (pagamento in ('dinheiro','pix','cartao','fiado')),
  entrega boolean not null default false,
  status text not null default 'concluida' check (status in ('entregar','concluida','cancelada')),
  desconto numeric(12,2) not null default 0 check (desconto >= 0),
  total numeric(12,2) not null check (total >= 0),
  obs text,
  criado_em timestamptz not null default now()
);
create table if not exists public.distri_itens (
  id uuid primary key default gen_random_uuid(),
  venda_id uuid not null references public.distri_vendas(id) on delete cascade,
  produto_id uuid not null references public.distri_produtos(id),
  nome text not null,
  tipo text not null check (tipo in ('un','cx')),
  qtd int not null check (qtd > 0),
  unidades int not null check (unidades > 0),
  preco numeric(12,2) not null
);
create table if not exists public.distri_vendas_custo (    -- só o dono lê
  venda_id uuid primary key references public.distri_vendas(id) on delete cascade,
  custo numeric(12,2) not null default 0
);
create table if not exists public.distri_recebimentos (
  id uuid primary key,
  cliente_id uuid not null references public.distri_clientes(id),
  valor numeric(12,2) not null check (valor > 0),
  forma text not null check (forma in ('dinheiro','pix','cartao')),
  por uuid not null references public.distri_equipe(user_id),
  criado_em timestamptz not null default now()
);
create table if not exists public.distri_despesas (        -- só o dono lê
  id uuid primary key,
  descricao text not null,
  categoria text not null default 'Outros',               -- 'Mercadoria' = compra para o estoque
  fornecedor text,
  valor numeric(12,2) not null check (valor > 0),
  vence_em date not null,
  pago_em date,
  criado_em timestamptz not null default now()
);
create table if not exists public.distri_movimentos (
  id uuid primary key default gen_random_uuid(),
  produto_id uuid not null references public.distri_produtos(id),
  unidades int not null,
  motivo text not null,
  por uuid not null references public.distri_equipe(user_id),
  criado_em timestamptz not null default now()
);
create index if not exists distri_vendas_data on public.distri_vendas(criado_em desc);
create index if not exists distri_vendas_cliente on public.distri_vendas(cliente_id);
create index if not exists distri_itens_venda on public.distri_itens(venda_id);
create index if not exists distri_receb_cliente on public.distri_recebimentos(cliente_id);
create index if not exists distri_receb_data on public.distri_recebimentos(criado_em desc);
create index if not exists distri_mov_produto on public.distri_movimentos(produto_id, criado_em desc);

-- Papel de quem está logado (nulo se não for da equipe ou estiver desativado)
create or replace function public.distri_papel() returns text
language sql stable security definer set search_path = '' as $$
  select papel from public.distri_equipe where user_id = auth.uid() and ativo $$;

create or replace function public.distri_exige(p_dono boolean) returns void
language plpgsql stable security definer set search_path = '' as $$
declare v text := public.distri_papel();
begin
  if v is null then raise exception 'Seu acesso não está ativo'; end if;
  if p_dono and v <> 'dono' then raise exception 'Só o dono pode fazer isso'; end if;
end $$;

-- Quanto cada cliente deve
create or replace view public.distri_saldos with (security_invoker = true) as
  select c.id as cliente_id,
    coalesce((select sum(v.total) from public.distri_vendas v
              where v.cliente_id = c.id and v.pagamento = 'fiado' and v.status <> 'cancelada'), 0)
  - coalesce((select sum(r.valor) from public.distri_recebimentos r where r.cliente_id = c.id), 0) as saldo
  from public.distri_clientes c;

create or replace function public.distri_vender(p_id uuid, p_itens jsonb, p_cliente uuid, p_pagamento text,
  p_entrega boolean, p_desconto numeric, p_obs text) returns uuid
language plpgsql security definer set search_path = '' as $$
declare i record; p record; v_un int; v_preco numeric; v_total numeric := 0; v_custo numeric := 0;
  v_limite numeric; v_saldo numeric; v_desc numeric := round(coalesce(p_desconto, 0), 2);
begin
  perform public.distri_exige(false);
  if exists (select 1 from public.distri_vendas where id = p_id) then return p_id; end if; -- toque repetido
  if jsonb_typeof(p_itens) is distinct from 'array' or jsonb_array_length(p_itens) = 0 then raise exception 'Venda sem produtos'; end if;
  if v_desc < 0 then raise exception 'Desconto inválido'; end if;
  if v_desc > 0 then perform public.distri_exige(true); end if;
  if p_cliente is null and (p_pagamento = 'fiado' or p_entrega) then raise exception 'Escolha o cliente'; end if;
  if p_cliente is not null then
    select limite into v_limite from public.distri_clientes where id = p_cliente and ativo for update;
    if not found then raise exception 'Cliente não encontrado'; end if;
  end if;
  -- trava os produtos sempre na mesma ordem, para duas vendas ao mesmo tempo não se atropelarem
  perform 1 from public.distri_produtos where id in (select (x->>'produto_id')::uuid from jsonb_array_elements(p_itens) x)
    order by id for update;

  insert into public.distri_vendas(id, cliente_id, vendedor_id, pagamento, entrega, status, desconto, total, obs)
  values (p_id, p_cliente, auth.uid(), p_pagamento, coalesce(p_entrega, false),
    case when p_entrega then 'entregar' else 'concluida' end, v_desc, 0, nullif(trim(p_obs), ''));

  for i in select (x->>'produto_id')::uuid as pid, x->>'tipo' as tipo, (x->>'qtd')::int as qtd from jsonb_array_elements(p_itens) x loop
    select pr.*, coalesce(c.custo_un, 0) as custo_un into p from public.distri_produtos pr
      left join public.distri_custos c on c.produto_id = pr.id where pr.id = i.pid and pr.ativo;
    if not found then raise exception 'Produto não encontrado'; end if;
    if i.qtd is null or i.qtd <= 0 then raise exception 'Quantidade inválida em %', p.nome; end if;
    v_un := i.qtd * case when i.tipo = 'cx' then p.un_por_cx else 1 end;
    v_preco := case when i.tipo = 'cx' then p.preco_cx else p.preco_un end;
    if p.estoque < v_un then raise exception 'Estoque insuficiente: %', p.nome; end if;
    update public.distri_produtos set estoque = estoque - v_un where id = p.id;
    insert into public.distri_itens(venda_id, produto_id, nome, tipo, qtd, unidades, preco)
      values (p_id, p.id, p.nome, i.tipo, i.qtd, v_un, v_preco);
    insert into public.distri_movimentos(produto_id, unidades, motivo, por) values (p.id, -v_un, 'Venda', auth.uid());
    v_total := v_total + i.qtd * v_preco;
    v_custo := v_custo + v_un * p.custo_un;
  end loop;
  if v_desc > v_total then raise exception 'Desconto maior que a venda'; end if;
  v_total := v_total - v_desc;
  if p_pagamento = 'fiado' and v_limite is not null then
    select saldo into v_saldo from public.distri_saldos where cliente_id = p_cliente;
    if v_saldo + v_total > v_limite then raise exception 'Passa do limite de fiado do cliente'; end if;
  end if;
  update public.distri_vendas set total = v_total where id = p_id;
  insert into public.distri_vendas_custo(venda_id, custo) values (p_id, round(v_custo, 2));
  return p_id;
end $$;

create or replace function public.distri_entregar(p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform public.distri_exige(false);
  update public.distri_vendas set status = 'concluida' where id = p_id and status = 'entregar';
end $$;

create or replace function public.distri_cancelar(p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare i record;
begin
  perform public.distri_exige(true);
  update public.distri_vendas set status = 'cancelada' where id = p_id and status <> 'cancelada';
  if not found then return; end if;
  for i in select * from public.distri_itens where venda_id = p_id order by produto_id loop
    update public.distri_produtos set estoque = estoque + i.unidades where id = i.produto_id;
    insert into public.distri_movimentos(produto_id, unidades, motivo, por) values (i.produto_id, i.unidades, 'Venda cancelada', auth.uid());
  end loop;
end $$;

create or replace function public.distri_receber(p_id uuid, p_cliente uuid, p_valor numeric, p_forma text) returns void
language plpgsql security definer set search_path = '' as $$
declare v_saldo numeric;
begin
  perform public.distri_exige(false);
  perform 1 from public.distri_clientes where id = p_cliente for update;
  if exists (select 1 from public.distri_recebimentos where id = p_id) then return; end if;
  select saldo into v_saldo from public.distri_saldos where cliente_id = p_cliente;
  if p_valor is null or p_valor <= 0 then raise exception 'Valor inválido'; end if;
  if v_saldo is null or p_valor > v_saldo then raise exception 'Valor maior que a dívida'; end if;
  insert into public.distri_recebimentos(id, cliente_id, valor, forma, por) values (p_id, p_cliente, p_valor, p_forma, auth.uid());
end $$;

create or replace function public.distri_salvar_cliente(p_id uuid, p_nome text, p_telefone text, p_endereco text, p_limite numeric) returns void
language plpgsql security definer set search_path = '' as $$
declare v_dono boolean := public.distri_papel() = 'dono';
begin
  perform public.distri_exige(false);
  if coalesce(trim(p_nome), '') = '' then raise exception 'Escreva o nome'; end if;
  -- limite de fiado é decisão do dono: cadastro feito por funcionário nasce com limite zero
  insert into public.distri_clientes(id, nome, telefone, endereco, limite)
    values (p_id, trim(p_nome), nullif(trim(p_telefone), ''), nullif(trim(p_endereco), ''), case when v_dono then p_limite else 0 end)
  on conflict (id) do update set nome = excluded.nome, telefone = excluded.telefone, endereco = excluded.endereco,
    limite = case when v_dono then excluded.limite else public.distri_clientes.limite end;
end $$;

create or replace function public.distri_cascos(p_cliente uuid, p_delta int) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform public.distri_exige(false);
  update public.distri_clientes set cascos = greatest(0, cascos + p_delta) where id = p_cliente;
end $$;

create or replace function public.distri_salvar_produto(p_id uuid, p_nome text, p_categoria text, p_un_por_cx int,
  p_preco_un numeric, p_preco_cx numeric, p_minimo int, p_custo_un numeric, p_ativo boolean) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform public.distri_exige(true);
  if coalesce(trim(p_nome), '') = '' then raise exception 'Escreva o nome'; end if;
  insert into public.distri_produtos(id, nome, categoria, un_por_cx, preco_un, preco_cx, minimo, ativo)
    values (p_id, trim(p_nome), p_categoria, p_un_por_cx, p_preco_un, p_preco_cx, p_minimo, p_ativo)
  on conflict (id) do update set nome = excluded.nome, categoria = excluded.categoria, un_por_cx = excluded.un_por_cx,
    preco_un = excluded.preco_un, preco_cx = excluded.preco_cx, minimo = excluded.minimo, ativo = excluded.ativo;
  insert into public.distri_custos(produto_id, custo_un) values (p_id, coalesce(p_custo_un, 0))
  on conflict (produto_id) do update set custo_un = excluded.custo_un;
end $$;

-- Compra: entra no estoque, recalcula o custo médio e vira conta (paga ou a pagar)
create or replace function public.distri_comprar(p_id uuid, p_produto uuid, p_unidades int, p_valor numeric,
  p_fornecedor text, p_vence date, p_pago boolean) returns void
language plpgsql security definer set search_path = '' as $$
declare p record; v_custo numeric;
begin
  perform public.distri_exige(true);
  if p_unidades is null or p_unidades <= 0 or p_valor is null or p_valor <= 0 then raise exception 'Confira quantidade e valor'; end if;
  select * into p from public.distri_produtos where id = p_produto for update;
  if not found then raise exception 'Produto não encontrado'; end if;
  if exists (select 1 from public.distri_despesas where id = p_id) then return; end if;
  select custo_un into v_custo from public.distri_custos where produto_id = p_produto;
  insert into public.distri_custos(produto_id, custo_un)
    values (p_produto, (p.estoque * coalesce(v_custo, 0) + p_valor) / (p.estoque + p_unidades))
  on conflict (produto_id) do update set custo_un = excluded.custo_un;
  update public.distri_produtos set estoque = estoque + p_unidades where id = p_produto;
  insert into public.distri_movimentos(produto_id, unidades, motivo, por) values (p_produto, p_unidades, 'Compra', auth.uid());
  insert into public.distri_despesas(id, descricao, categoria, fornecedor, valor, vence_em, pago_em)
    values (p_id, p.nome, 'Mercadoria', nullif(trim(p_fornecedor), ''), p_valor, p_vence, case when p_pago then p_vence end);
end $$;

-- Contagem: informa quanto há de verdade na prateleira
create or replace function public.distri_contar(p_produto uuid, p_estoque int, p_motivo text) returns void
language plpgsql security definer set search_path = '' as $$
declare v int;
begin
  perform public.distri_exige(true);
  if p_estoque is null or p_estoque < 0 then raise exception 'Quantidade inválida'; end if;
  select estoque into v from public.distri_produtos where id = p_produto for update;
  if not found or v = p_estoque then return; end if;
  update public.distri_produtos set estoque = p_estoque where id = p_produto;
  insert into public.distri_movimentos(produto_id, unidades, motivo, por)
    values (p_produto, p_estoque - v, coalesce(nullif(trim(p_motivo), ''), 'Contagem'), auth.uid());
end $$;

create or replace function public.distri_despesa(p_id uuid, p_descricao text, p_categoria text, p_valor numeric, p_vence date, p_pago boolean) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform public.distri_exige(true);
  if coalesce(trim(p_descricao), '') = '' then raise exception 'Escreva a descrição'; end if;
  if p_categoria = 'Mercadoria' then raise exception 'Use Registrar compra para mercadoria'; end if;
  insert into public.distri_despesas(id, descricao, categoria, valor, vence_em, pago_em)
    values (p_id, trim(p_descricao), p_categoria, p_valor, p_vence, case when p_pago then p_vence end)
  on conflict (id) do nothing;
end $$;

create or replace function public.distri_pagar(p_id uuid, p_dia date) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform public.distri_exige(true);
  update public.distri_despesas set pago_em = p_dia where id = p_id;
end $$;

-- Compra não se apaga por aqui: ela já mexeu no estoque e no custo
create or replace function public.distri_apagar_despesa(p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform public.distri_exige(true);
  delete from public.distri_despesas where id = p_id and categoria <> 'Mercadoria';
end $$;

-- Permissões: visitante não vê nada; logado só lê, e só o que o papel dele permite
do $$ declare t text; f record; begin
  foreach t in array array['equipe','produtos','clientes','vendas','itens','recebimentos','movimentos','custos','vendas_custo','despesas'] loop
    execute format('alter table public.distri_%s enable row level security', t);
    execute format('revoke all on public.distri_%s from anon, authenticated', t);
    execute format('grant select on public.distri_%s to authenticated', t);
    execute format('grant all on public.distri_%s to service_role', t);
    execute format('drop policy if exists ler on public.distri_%s', t);
    execute format('create policy ler on public.distri_%s for select to authenticated using (%s)', t,
      case when t in ('custos','vendas_custo','despesas') then $q$(select public.distri_papel()) = 'dono'$q$
           else '(select public.distri_papel()) is not null' end);
    if not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'distri_' || t) then
      execute format('alter publication supabase_realtime add table public.distri_%s', t);
    end if;
  end loop;
  revoke all on public.distri_saldos from anon, authenticated;
  grant select on public.distri_saldos to authenticated;
  for f in select oid::regprocedure as s from pg_proc where pronamespace = 'public'::regnamespace and proname like 'distri\_%' loop
    execute format('revoke all on function %s from public, anon', f.s);
    execute format('grant execute on function %s to authenticated', f.s);
  end loop;
end $$;
