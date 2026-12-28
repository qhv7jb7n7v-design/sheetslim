// What the pane does not check, and what it does not clean up. Nothing in the workbook has changed on any of these.
import { shown } from './dom.js';

/** The check did not happen. */
export function no(ui, state) {
  const { t, p, words } = ui;
  const { screen, host } = state;
  const isMac = host.system === 'mac';
  const body = {
    format: () => [
      t('panel.no.format.text', { extension: shown(`.${screen.extension}`, 20) }),
      t('panel.no.format.advice'),
      isMac && screen.extension === 'xlsb' ? t('panel.no.format.mac') : null,
    ],
    memory: () => [
      screen.over ? t('panel.no.memory.text', { limit: words.size(screen.over.limit), size: words.size(screen.over.size) }) : null,
      screen.over ? null : t('panel.no.memory.short'),
      t(isMac ? 'panel.no.memory.mac' : 'panel.no.memory.other'),
    ],
  }[screen.kind]?.() ?? [t(`panel.no.${screen.kind}.text`)];
  const isFinal = screen.kind === 'old' || Boolean(screen.over);
  return {
    title: t(`panel.no.${screen.kind}.title`),
    body: body.filter(Boolean).map((text) => p(text)),
    note: screen.kind === 'old' ? '' : t('panel.stop.same'),
    nav: isFinal ? [] : [ui.button(t('panel.retry'), 'check', { name: 'primary' })],
  };
}

/** The clean-up did not begin. */
export function stop(ui, state) {
  const { t, p } = ui;
  const { kind } = state.screen;
  const back = ui.button(t('ui.simple.back'), 'back');
  const again = [back, ui.button(t('panel.retry'), 'retry', { name: 'primary' })];
  const words = kind === 'network' ? 'panel.no.network' : `panel.stop.${kind}`;
  const memory = state.host.system === 'mac' ? 'panel.no.memory.mac' : 'panel.no.memory.other';
  return {
    title: t(`${words}.title`),
    body: [p(t(`${words}.text`)), kind === 'memory' ? p(t(memory)) : null],
    note: t('panel.stop.same'),
    nav: {
      readOnly: () => [back, ui.button(t('panel.again'), 'check')],
      old: () => [back],
      changed: () => [ui.button(t('panel.stop.changed.go'), 'see', { name: 'primary' })],
      failed: () => [back, ui.button(t('panel.again'), 'check')],
      notCompared: () => [back, ui.button(t('panel.again'), 'check')],
    }[kind]?.() ?? again,
  };
}
