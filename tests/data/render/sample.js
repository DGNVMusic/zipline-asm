// Upload a file and report its address.
import { readFile } from 'node:fs/promises';

/*
 * A block comment.
 */
const LIMIT = 1_000_000;

export async function upload(path, token) {
  const body = new FormData();
  body.append('file', new Blob([await readFile(path)]), path);
  const response = await fetch("https://example.com/api/upload", {
    method: 'POST',
    headers: { authorization: token },
    body,
  });
  if (!response.ok) throw new Error(`failed: ${response.status}`); // trailing
  return (await response.json()).files[0].url;
}
