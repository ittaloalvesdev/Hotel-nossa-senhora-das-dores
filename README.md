# Hotel Nossa Senhora das Dores — Sistema de gestão

Sistema web da recepção, governança e gerência do hotel: 36 quartos (térreo 1–19, 1º andar 20–23, 2º andar 24–36; o 1 está indisponível), reservas, recibos, funcionários e salários, check-in e check-out, hóspedes, limpeza, financeiro, relatórios e histórico de atividades.

- **Site:** arquivos estáticos (`index.html`), publicados no Vercel.
- **Banco de dados e login:** Supabase, projeto `hotel-nsd` (região São Paulo).
- **Estrutura do banco:** `supabase/schema.sql` (já aplicada no projeto).

## Publicar no Vercel

1. Entre em [vercel.com](https://vercel.com) com a sua conta do GitHub.
2. Clique em **Add New… → Project** e escolha o repositório `hotel-nsd`.
3. Em *Framework Preset*, deixe **Other**. Não precisa de comando de build.
4. Clique em **Deploy**. Em cerca de 1 minuto o Vercel mostra o endereço (algo como `hotel-nsd.vercel.app`).

A cada alteração enviada ao GitHub, o Vercel publica a nova versão sozinho.

## Depois do primeiro deploy (obrigatório)

No painel do Supabase, abra o projeto **hotel-nsd** → **Authentication → URL Configuration**:

- **Site URL:** coloque o endereço do Vercel (ex.: `https://hotel-nsd.vercel.app`).
- **Redirect URLs:** adicione o mesmo endereço.

Sem isso, os links de confirmação de e-mail e de "esqueci minha senha" apontam para o lugar errado.

## Primeiro acesso

1. Abra o site e toque em **Criar conta**. **A primeira conta criada vira Gerente automaticamente**, então crie a sua antes de divulgar o endereço.
2. Confirme o e-mail pelo link que chegar e entre.
3. Funcionários criam a própria conta pelo mesmo site. O pedido aparece em **Equipe**, onde a gerência aprova e escolhe a função.

## Funções

| Função | O que acessa |
| --- | --- |
| Gerente | Tudo, inclusive financeiro, relatórios e equipe |
| Recepção | Início, mapa, reservas, hóspedes, quartos, governança e atividades |
| Governança | Governança e situação dos quartos |

As permissões valem no próprio banco de dados (Row Level Security), não só na tela.

## Domínio próprio (opcional)

No Vercel: projeto → **Settings → Domains** → adicione, por exemplo, `sistema.hotelnsdores.com.br` e siga as instruções de DNS. Depois atualize a *Site URL* no Supabase com o novo endereço.
