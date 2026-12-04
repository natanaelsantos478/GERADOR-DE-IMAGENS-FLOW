import { addTexts } from '../i18n';
import { registerPanel } from '../registry';
import { GmPanel } from './GmPanel';

addTexts({
  'ui.panel.gm': 'Mestre do jogo',
  'ui.gm.online': 'Modelo local ligado', 'ui.gm.offline': 'Modelo local desligado', 'ui.gm.checking': 'Verificando…', 'ui.gm.check': 'Verificar',
  'ui.gm.howto': 'No computador, abra um terminal na pasta do jogo e rode: npm run gm. Funciona só no PC que tem o modelo instalado.',
  'ui.gm.event': 'Criar acontecimento', 'ui.gm.auto': 'Automático (a cada 30 dias de jogo)', 'ui.gm.hear': 'Ouvir o líder',
  'ui.gm.busy': 'O modelo está pensando…',
});
registerPanel({ id: 'gm', titleKey: 'ui.panel.gm', icon: 'news', component: GmPanel, group: 'state', order: 5, width: 420 });
