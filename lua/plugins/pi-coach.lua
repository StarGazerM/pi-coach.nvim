return {
  {
    "aliou/nvim-pi",
    event = "VeryLazy",
    config = function()
      require("pi-nvim").setup({
        auto_start = true,
        win = {
          layout = "auto",
          width_threshold = 150,
          width = 80,
          height = 20,
        },
      })

      require("pi-coach").setup({
        -- Uncomment these to override the model selected in Pi itself.
        -- provider = "your-provider",
        -- model = "your-model",
        auto_open = true,
        debounce_ms = 2500,
        cooldown_ms = 12000,
        thinking = "low",
        action_thinking = "medium",
      })
    end,
    keys = {
      {
        "<leader>ac",
        function()
          require("pi-coach").toggle()
        end,
        desc = "Pi Code Coach",
      },
      {
        "<leader>aC",
        function()
          require("pi-coach").analyze(vim.api.nvim_get_current_buf(), "manual", true)
        end,
        desc = "Analyze with Pi Coach",
      },
      {
        "<leader>ag",
        function()
          require("pi-coach").prompt_goal()
        end,
        desc = "Set Pi Coach Goal",
      },
      {
        "<leader>ap",
        function()
          require("pi-nvim").toggle()
        end,
        desc = "Toggle Pi",
      },
    },
  },
}
