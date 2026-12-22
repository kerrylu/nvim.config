return {
  'ibhagwan/fzf-lua',
  keys = {
    { '<leader>/', function() require('fzf-lua').blines() end, desc = 'Fuzzy search current buffer' },
  },
  opts = {},
}
