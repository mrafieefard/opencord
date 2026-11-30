import { cleanChannelName, kebabName } from '../kebab';

describe('kebab names', () => {
  // Fails if a text channel's name keeps capitals, spaces or punctuation, or dashes at its ends are sent.
  it('turns "Release Notes!" into release-notes', () => {
    expect(kebabName('Release Notes!')).toBe('release-notes');
    expect(kebabName('a  --  b_c')).toBe('a-b_c');
    expect(kebabName('Ünï côde 9')).toBe('ünï-côde-9');
    expect(cleanChannelName('  -general-  ', true)).toBe('general');
    expect(cleanChannelName('  General Chat ', false)).toBe('General Chat');
  });
});
