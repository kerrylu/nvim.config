local function split_reference(ref)
  local path, line = ref:match("^(.-):L?(%d+)")
  return path or ref, tonumber(line)
end

local function open_at_typed_line(prompt_bufnr)
  local actions = require('telescope.actions')
  local action_state = require('telescope.actions.state')
  actions.select_default:replace(function()
    local _, line = split_reference(action_state.get_current_picker(prompt_bufnr):_get_prompt())
    local entry = action_state.get_selected_entry()
    actions.close(prompt_bufnr)
    if not entry then
      return
    end
    vim.cmd.edit(vim.fn.fnameescape(entry.path or entry.value))
    if line then
      vim.api.nvim_win_set_cursor(0, { math.min(line, vim.api.nvim_buf_line_count(0)), 0 })
      vim.cmd("normal! zz")
    end
  end)
  return true
end

return {
  'nvim-telescope/telescope.nvim', version = '0.2.2',
  dependencies = { {'nvim-lua/plenary.nvim'} },
  config = function()
    local builtin = require('telescope.builtin')

    vim.keymap.set('n', '<leader>ff', builtin.find_files, {})
    vim.keymap.set('n', '<leader>fg', builtin.live_grep, {})

    require('telescope').setup {
      defaults = {
        vimgrep_arguments = {
          "rg",              -- Use ripgrep
          "--follow",        -- Follow symbolic links
          "--no-heading",    -- Don't group matches by each file
          "--with-filename", -- Print the file path with the matched lines
          "--line-number",   -- Show line numbers
          "--column",        -- Show column numbers
          "--smart-case",    -- Smart case search
          "--fixed-strings", -- Allow special characters by disabling regex
        }
      },
      pickers = {
        find_files = {
          on_input_filter_cb = function(prompt)
            return { prompt = (split_reference(prompt)) }
          end,
          attach_mappings = open_at_typed_line,
        },
      },
    }
  end
}
