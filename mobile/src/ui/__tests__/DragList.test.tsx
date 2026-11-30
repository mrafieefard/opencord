// DragList: rows dragged by their handle, dropped once when the finger lifts.
import { act, render, screen } from '@testing-library/react-native';
import { GestureHandlerRootView, State } from 'react-native-gesture-handler';
import { fireGestureHandler, getByGestureTestId } from 'react-native-gesture-handler/jest-utils';

import { DragList, landingIndex } from '../DragList';
import { Text } from '../Text';
import { ThemeProvider } from '../theme/ThemeProvider';

const ROW = 50;
const ITEMS = ['a', 'b', 'c', 'd'];

async function draw(canDrag: (item: string) => boolean = () => true) {
  const onDrop = jest.fn();
  const onDragging = jest.fn();
  await render(
    <ThemeProvider>
      <GestureHandlerRootView>
        <DragList
          items={ITEMS}
          keyOf={(item) => item}
          rowHeight={ROW}
          canDrag={canDrag}
          renderRow={(item) => <Text variant="body">{item}</Text>}
          onDrop={onDrop}
          onDragging={onDragging}
          handleLabel={(item) => `Move ${item}`}
        />
      </GestureHandlerRootView>
    </ThemeProvider>,
  );
  return { onDrop, onDragging };
}

async function dragBy(key: string, steps: number[], end: State = State.END) {
  const [first = 0, ...rest] = steps;
  await act(async () =>
    fireGestureHandler(getByGestureTestId(`drag-${key}`), [
      { state: State.BEGAN, translationY: 0 },
      { state: State.ACTIVE, translationY: first },
      ...rest.map((translationY) => ({ translationY })),
      { state: end, translationY: steps.at(-1) ?? 0 },
    ]),
  );
}

describe('DragList', () => {
  it('lands a row where the finger lifts, counted in rows', () => {
    expect(landingIndex(1, 0, ROW, 4)).toBe(1);
    expect(landingIndex(1, 74, ROW, 4)).toBe(2);
    expect(landingIndex(1, 76, ROW, 4)).toBe(3);
    expect(landingIndex(1, -500, ROW, 4)).toBe(0);
    expect(landingIndex(1, 500, ROW, 4)).toBe(3);
  });

  // Fails if a drop is sent on every move rather than once when the finger
  // lifts, or carries the index rather than the row's key.
  it('drops once, when the finger lifts', async () => {
    const { onDrop, onDragging } = await draw();
    await dragBy('a', [10, 40, 90, 110]);
    expect(onDrop.mock.calls).toEqual([['a', 2]]);
    expect(onDragging.mock.calls).toEqual([[true], [false]]);

    // Twice in a row: the second drag drops on its own.
    await dragBy('d', [-60, -150]);
    expect(onDrop.mock.calls).toEqual([
      ['a', 2],
      ['d', 0],
    ]);
  });

  // Fails if a drag that comes back to where it started, or is cancelled, still drops.
  it('a drag back to its place or cancelled drops nothing', async () => {
    const { onDrop } = await draw();
    await dragBy('b', [60, 10]);
    await dragBy('b', [120], State.CANCELLED);
    expect(onDrop).not.toHaveBeenCalled();
  });

  // Fails if a row that can't be dragged still gets a handle.
  it('only draggable rows have a handle', async () => {
    await draw((item) => item !== 'c');
    expect(screen.getByLabelText('Move a')).toBeTruthy();
    expect(screen.queryByLabelText('Move c')).toBeNull();
    expect(() => getByGestureTestId('drag-c')).toThrow();
  });
});
