// Função "distri-equipe" do Supabase: só o dono cria acesso, troca senha e ativa/desativa funcionário.
import { createClient } from 'npm:@supabase/supabase-js@2.45.4';

const cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
};
const resp = (corpo: unknown, status = 200) =>
  new Response(JSON.stringify(corpo), { status, headers: { ...cors, 'Content-Type': 'application/json' } });
// Erros de uso voltam com status 200 e campo "erro", para o app mostrar a frase.
const erro = (m: string) => resp({ erro: m });

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors });
  const adm = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!);
  const token = (req.headers.get('Authorization') ?? '').replace('Bearer ', '');
  const { data: { user } } = await adm.auth.getUser(token);
  if (!user) return resp({ erro: 'Entre de novo' }, 401);
  const { data: eu } = await adm.from('distri_equipe').select('papel,ativo').eq('user_id', user.id).maybeSingle();
  if (!eu?.ativo || eu.papel !== 'dono') return resp({ erro: 'Só o dono pode fazer isso' }, 403);

  const { acao, nome, usuario, senha, user_id, ativo } = await req.json();
  if ((acao === 'criar' || acao === 'senha') && String(senha ?? '').length < 8) return erro('A senha precisa de 8 caracteres ou mais');

  if (acao === 'criar') {
    const u = String(usuario ?? '').trim().toLowerCase();
    if (!/^[a-z0-9._-]{3,20}$/.test(u)) return erro('Usuário: de 3 a 20 letras ou números, sem espaço nem acento');
    if (!String(nome ?? '').trim()) return erro('Escreva o nome');
    const { data, error } = await adm.auth.admin.createUser({ email: `${u}@equipe.invalid`, password: senha, email_confirm: true });
    if (error) return erro(/already|exists/i.test(error.message) ? 'Esse usuário já existe' : 'Não consegui criar o acesso');
    const { error: e2 } = await adm.from('distri_equipe').insert({ user_id: data.user.id, nome: String(nome).trim(), usuario: u });
    if (e2) { await adm.auth.admin.deleteUser(data.user.id); return erro('Não consegui criar o acesso'); }
    return resp({ ok: true });
  }

  // As outras ações valem só para funcionários desta equipe, nunca para outros usuários do projeto
  const { data: alvo } = await adm.from('distri_equipe').select('papel').eq('user_id', user_id).maybeSingle();
  if (alvo?.papel !== 'funcionario') return erro('Funcionário não encontrado');
  if (acao === 'senha') {
    const { error } = await adm.auth.admin.updateUserById(user_id, { password: senha });
    return error ? erro('Não consegui trocar a senha') : resp({ ok: true });
  }
  if (acao === 'ativo') {
    const { error } = await adm.from('distri_equipe').update({ ativo: !!ativo }).eq('user_id', user_id);
    return error ? erro('Não consegui salvar') : resp({ ok: true });
  }
  return erro('Ação desconhecida');
});
