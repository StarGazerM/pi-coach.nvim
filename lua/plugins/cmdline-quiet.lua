return {
  {
    "saghen/blink.cmp",
    opts = {
      cmdline = {
        completion = {
          menu = {
            -- Keep command completion available on demand without opening the
            -- full command list as soon as `:` is pressed.
            auto_show = false,
          },
        },
      },
    },
  },
}
