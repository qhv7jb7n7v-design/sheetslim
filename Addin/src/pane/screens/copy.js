// Before the clean-up, where the file on the disk is no way back: save a copy, or go on without one. The pane never says
// that a copy was saved: only the person can see that.

export function copy(ui, state) {
  const { t, p } = ui;
  const { kind, text, byHand } = state.screen;
  const answer = (value) => ({ type: 'answer', value });
  const back = ui.button(t('ui.simple.back'), answer('cancel'));
  const save = (key) => ui.button(t(key), 'offer', { name: 'primary' });
  // ⌘S would replace a file Excel opens by one it may not open.
  const isRisk = state.report.opening !== 'fine' && state.gate?.wasSaved === true;
  const byHandText = () => (isRisk ? t('panel.copy.byHandLive') : byHand === 'panel.copy.byHandText' ? t(byHand, { keys: t(`panel.keys.save.${state.host.system}`) }) : t(byHand));
  return {
    step: 'choose',
    ...{
      first: () => ({
        title: t('panel.copy.title'), body: [p(t(text))], note: t('panel.stop.same'),
        nav: [back, ui.button(t('panel.copy.without'), answer('without')), save('panel.choose.copy')],
      }),
      changed: () => ({
        title: t('panel.copy.changed'), body: [p(t('panel.copy.changedText'))], note: t('panel.stop.same'),
        nav: [back, ui.button(t('panel.copy.keep'), answer('without')), save('panel.copy.again')],
      }),
      asked: () => ({
        title: t('panel.copy.asked'), body: [p(t('panel.copy.askedText')), ui.details(t('panel.copy.byHand'), [p(byHandText())])], note: t('panel.stop.same'),
        nav: [back, ui.button(t('panel.copy.again'), 'offer'), ui.button(t('panel.copy.yes'), answer('copied'), { name: 'primary' })],
      }),
    }[kind](),
  };
}
