export const attach: (surfaceId: string, width: number, height: number) => boolean;
export const detach: () => void;
export const blit: (x: number, y: number, w: number, h: number, offset: number,
  stride: number, pixels: ArrayBuffer) => void;
export const present: () => void;
