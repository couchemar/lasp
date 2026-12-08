import fetchJson from "./fetch.js";

const cache = new Map();

function key(user, page) {
  return user + ":" + page;
}

export function load(user, page) {
  const k = key(user, page);
  if (cache.has(k)) {
    return cache.get(k);
  }
  const result = fetchJson("/api/" + k);
  cache.set(k, result);
  return result;
}

class Pager {
  next(user) {
    let page = 1;
    return load(user, page);
  }
}
