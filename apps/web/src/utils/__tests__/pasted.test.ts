import { describe, expect, it } from 'vitest';
import { readPasted } from '../pasted';

const image = (name: string, type = 'image/png') => new File(['x'], name, { type });

function clipboard({ text = '', html = '', files = [] as File[] }) {
  const items = files.map((file) => ({ type: file.type, getAsFile: () => file }));
  const getData = (type: string) => ({ 'text/plain': text, 'text/html': html })[type] ?? '';
  return { items, getData } as unknown as DataTransfer;
}
const read = (content: Parameters<typeof clipboard>[0]) => {
  const { images, text } = readPasted(clipboard(content));
  return images.length > 0 ? images.map(({ name }) => name) : text;
};

describe('readPasted', () => {
  it('takes the text of a table that is also there as a picture', () => {
    const html = '<table><tr><td>eins</td></tr><tr><td>zwei</td></tr></table>';
    expect(read({ text: 'eins\nzwei', html, files: [image('image.png')] })).toBe('eins\nzwei');
    expect(read({ text: 'eins\nzwei', files: [image('image.png')] })).toBe('eins\nzwei');
    // Also a cell with the name of an image
    const cell = '<table><tr><td>logo.png</td></tr></table>';
    expect(read({ text: 'logo.png', html: cell, files: [image('image.png')] })).toBe('logo.png');
  });

  it('takes the picture if a browser has copied nothing else', () => {
    const html = '<meta charset="utf-8"><!--StartFragment--><img src="https://example.org/a.png" alt="A"><!--EndFragment-->';
    expect(read({ html, files: [image('image.png')] })).toEqual(['image.png']);
    expect(read({ text: 'https://example.org/a.png', html, files: [image('image.png')] })).toEqual(['image.png']);
  });

  it('takes image files although their names are there as text', () => {
    const files = [image('Foto 1.jpg', 'image/jpeg'), image('Plan.png')];
    expect(read({ text: 'Foto 1.jpg\nPlan.png', files })).toEqual(['Foto 1.jpg', 'Plan.png']);
    // Without the ending, with the folder, and a browser that calls every file the same
    expect(read({ text: 'Plan', files: [image('Plan.png')] })).toEqual(['Plan.png']);
    expect(read({ text: '/tmp/Plan.png', files: [image('Plan.png')] })).toEqual(['Plan.png']);
    expect(read({ text: 'Plan.png', files: [image('image.png')] })).toEqual(['image.png']);
  });

  it('takes a screenshot, and one picture in two formats only once', () => {
    expect(read({ files: [image('image.png')] })).toEqual(['image.png']);
    expect(read({ files: [image('image.png'), image('image.jpeg', 'image/jpeg')] })).toEqual(['image.png']);
    expect(read({ files: [image('image.png'), image('image.png')] })).toEqual(['image.png', 'image.png']);
  });

  it('leaves everything else as text', () => {
    expect(read({ text: 'Hallo', html: '<b>Hallo</b>' })).toBe('Hallo');
    expect(read({ text: 'Notiz.pdf', files: [new File(['x'], 'Notiz.pdf', { type: 'application/pdf' })] })).toBe('Notiz.pdf');
  });
});
