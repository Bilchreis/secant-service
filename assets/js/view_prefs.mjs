// What the user chose for how pages look, kept per browser. Each choice is an
// attribute on <html>, outside the LiveView DOM, that CSS and the buttons read.
//
// The choices come from the root layout, whose inline script sets the attributes
// before the first paint: `{name: {key, attr, values: [from `from` px on, below], from}}`.

export const VIEW_CHOICE_EVENT = "secant:view-choice";

/** The stored value if it is a valid one, else the default for the window's width. */
export function effective(choice, stored, atLeast) {
  if (choice.values.includes(stored)) return stored;
  return choice.values[atLeast(choice.from) ? 0 : 1];
}

/** The other value of a choice between two. */
export const other = (choice, value) => choice.values[value === choice.values[0] ? 1 : 0];

/**
 * The choices of a page. `env` is the window: `root` (the element with the
 * attributes), `atLeast(px)`, `storage()` (which may throw) and `changed(name)`.
 */
export function createPrefs(choices, env) {
  // what could not be stored holds until the page is loaded again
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
    /** To call after the window crossed a breakpoint, or another tab chose. */
    refresh: () => Object.keys(choices).forEach(apply),
  };
}
