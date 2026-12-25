const komodoPollInterval = 1_000;

globalThis.setTimeout = new Proxy(setTimeout, {
  apply(timer, receiver, [callback, delay, ...args]) {
    return Reflect.apply(timer, receiver, [callback, delay === komodoPollInterval ? 0 : delay, ...args]);
  },
});
