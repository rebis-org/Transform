Transform.provide("rules", 1, {
  list() {
    return [
      { name: "Build folders", pattern: "(^|/)build/", kind: "glob" },
    ];
  },
});
