# Gelada: gestão de distribuidora de bebidas

- `index.html`: o app inteiro. Sem as chaves do Supabase, abre em demonstração.
- `schema.sql`: tabelas, permissões e regras (venda, estoque, fiado, compras).
- `funcao-equipe/index.ts`: função do Supabase `distri-equipe`, que cria e desativa acessos de funcionários.

## Colocar no ar
1. Rodar `schema.sql` no projeto Supabase e publicar a função `distri-equipe`.
2. Criar o usuário do dono em Authentication (e-mail e senha, já confirmado) e rodar:
   `insert into distri_equipe(user_id, nome, usuario, papel) select id, 'Dono', 'dono', 'dono' from auth.users where email = 'EMAIL';`
3. Trocar `__SUPABASE_URL__` e `__SUPABASE_ANON_KEY__` no `index.html` (chave pública, nunca a secreta) e publicar.
