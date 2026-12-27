// What the user chose for system views, kept per browser: the scale of
// drawings and the form of the rail of systems. Each is an attribute on
// <html>, outside the LiveView DOM, that CSS and the buttons read.
//
// What there is to choose, with the default for the window's width, comes from
// the root layout, whose inline script sets the attributes before the first
// paint: `{name: {key, attr, values: [from `from` px on, below], from}}`.

export const VIEW_CHOICE_EVENT = "secant:view-choice";

/**
 * The value in effect: the stored one if it is one, else the default.
 * `atLeast(px)` says whether the window is that wide.
 */
export function effective(choice, stored, atLeast) {
  if (choice.values.includes(stored)) return stored;
  return choice.values[atLeast(choice.from) ? 0 : 1];
}

/** The value after `value` of a choice between two. */
export const other = (choice, value) => choice.values[value === choice.values[0] ? 1 : 0];

/**
 * The choices of a page. `env` has the window's parts it needs: `root` (the
 * element with the attributes), `atLeast(px)`, `storage()` (which may throw) and
 * `changed(name)`.
 */
export function createPrefs(choices, env) {
  // what could not be stored, and holds until the page is loaded again
  const unstored = {};

  const stored = (name) => {
    if (name in unstored) return unstored[name];
    try {
      return env.storage().getItem(choices[name].key);
    } catch (_e) {
      return null;
    }
  };

  const apply = (name) => {
    const { attr } = choices[name];
    const value = effective(choices[name], stored(name), env.atLeast);
    if (env.root.getAttribute(attr) === value) return;
    env.root.setAttribute(attr, value);
    env.changed(name);
  };

  return {
    get: (name) => env.root.getAttribute(choices[name].attr),
    set(name, value) {
      if (!choices[name].values.includes(value)) return;
      try {
        env.storage().setItem(choices[name].key, value);
        delete unstored[name];
      } catch (_e) {
        unstored[name] = value;
      }
      apply(name);
    },
    toggle(name) {
      this.set(name, other(choices[name], this.get(name)));
    },
    /** Again after the window crossed a breakpoint, or another tab chose. */
    refresh: () => Object.keys(choices).forEach(apply),
  };
}
