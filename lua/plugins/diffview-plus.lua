local function git(args)
  local out = vim.system(vim.list_extend({ 'git' }, args), { text = true }):wait()
  if out.code ~= 0 then
    return nil
  end
  local line = vim.trim(out.stdout or '')
  return line ~= '' and line or nil
end

local function ref_exists(ref)
  return git({ 'rev-parse', '--verify', '--quiet', ref }) ~= nil
end

-- Order: the open PR's base (what GitHub diffs against), the remote's live default branch
-- (cached origin/HEAD goes stale when the default is renamed), then the cached origin/HEAD.
local function resolve_base()
  if vim.fn.executable('gh') == 1 then
    local pr = vim.system({ 'gh', 'pr', 'view', '--json', 'baseRefName', '-q', '.baseRefName' }, { text = true }):wait()
    local branch = pr.code == 0 and vim.trim(pr.stdout or '') or ''
    if branch ~= '' and ref_exists('origin/' .. branch) then
      return 'origin/' .. branch
    end
  end

  local symref = git({ 'ls-remote', '--symref', 'origin', 'HEAD' })
  local default = symref and symref:match('ref: refs/heads/(%S+)')
  if default and ref_exists('origin/' .. default) then
    return 'origin/' .. default
  end

  return git({ 'rev-parse', '--abbrev-ref', 'origin/HEAD' }) or 'origin/main'
end

local revealed = {}

local buttons = {
  { label = '[+5]', lines = 5 },
  { label = '[+50]', lines = 50 },
  { label = '[all]' },
}

local function in_ranges(ranges, lnum)
  for _, range in ipairs(ranges) do
    if lnum >= range[1] and lnum <= range[2] then
      return true
    end
  end
  return false
end

-- Side-by-side can't use manual folds (diff=true + foldmethod=manual can hang Neovim, see
-- diffview.nvim#552) and foldmethod=diff can't be partially opened, so both windows fold with an
-- expr built from the same hunks. Unchanged regions have equal length on both sides, so the
-- folds line up and a reveal on one side maps 1:1 onto the other.
local side_hunks = {}

local function side_pair()
  local view = require('diffview.lib').get_current_view()
  local layout = view and view.cur_layout
  if not (layout and layout.a and layout.b and not layout.c and layout.a.file and layout.b.file) then
    return nil
  end
  return layout
end

local function buf_text(bufnr)
  return table.concat(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), '\n') .. '\n'
end

local function context_lines()
  return tonumber(vim.o.diffopt:match('context:(%d+)')) or 6
end

local function visible_ranges(hunks, side, line_count)
  local context = context_lines()
  local offset = side == 'a' and 1 or 3
  local ranges = {}
  for _, hunk in ipairs(hunks) do
    local start, count = hunk[offset], hunk[offset + 1]
    local first = math.max(1, (count > 0 and start or start + 1) - context)
    local last = math.min(line_count, (count > 0 and start + count - 1 or start) + context)
    local previous = ranges[#ranges]
    if previous and first <= previous[2] + 1 then
      previous[2] = math.max(previous[2], last)
    else
      table.insert(ranges, { first, last })
    end
  end
  return ranges
end

local function side_state(layout)
  local a, b = layout.a.file.bufnr, layout.b.file.bufnr
  if not (a and b and vim.api.nvim_buf_is_valid(a) and vim.api.nvim_buf_is_valid(b)) then
    return nil
  end
  local key = table.concat({ a, b, vim.b[a].changedtick, vim.b[b].changedtick, vim.o.diffopt }, ':')
  if side_hunks.key ~= key then
    local hunks = vim.text.diff(buf_text(a), buf_text(b), {
      result_type = 'indices',
      algorithm = vim.o.diffopt:match('algorithm:(%w+)'),
    })
    side_hunks = {
      key = key,
      hunks = hunks,
      a = visible_ranges(hunks, 'a', vim.api.nvim_buf_line_count(a)),
      b = visible_ranges(hunks, 'b', vim.api.nvim_buf_line_count(b)),
    }
  end
  return side_hunks
end

function _G.diffview_side_foldexpr(lnum)
  local side = vim.w.diffview_side
  local layout = side and side_pair()
  local state = layout and side_state(layout)
  if not state then
    return 0
  end
  if in_ranges(state[side], lnum) or in_ranges(revealed[vim.api.nvim_get_current_buf()] or {}, lnum) then
    return 0
  end
  return 1
end

local function map_to_other_side(hunks, side, lnum)
  local line_map = require('diffview.line_map')
  if side == 'a' then
    return (line_map.map(hunks, lnum))
  end
  local swapped = vim.tbl_map(function(hunk)
    return { hunk[3], hunk[4], hunk[1], hunk[2] }
  end, hunks)
  return (line_map.map(swapped, lnum))
end

local function reveal_ranges(first, last, lines, line_count)
  if not lines then
    return { { first, last } }
  end
  local ranges = {}
  if first > 1 then
    table.insert(ranges, { first, math.min(last, first + lines - 1) })
  end
  if last < line_count or first == 1 then
    table.insert(ranges, { math.max(first, last - lines + 1), last })
  end
  return ranges
end

local function add_revealed(winid, ranges)
  local bufnr = vim.api.nvim_win_get_buf(winid)
  revealed[bufnr] = vim.list_extend(revealed[bufnr] or {}, ranges)
  vim.api.nvim_win_call(winid, function()
    vim.wo.foldexpr = vim.wo.foldexpr
    vim.cmd('normal! zX')
  end)
end

local function reveal(winid, lnum, lines)
  local first, last, line_count = unpack(vim.api.nvim_win_call(winid, function()
    return { vim.fn.foldclosed(lnum), vim.fn.foldclosedend(lnum), vim.fn.line('$') }
  end))
  if first == -1 then
    return
  end
  local ranges = reveal_ranges(first, last, lines, line_count)
  local side = vim.w[winid].diffview_side
  local layout = side and side_pair()
  local state = layout and side_state(layout)
  if state then
    local other = side == 'a' and layout.b or layout.a
    add_revealed(other.id, vim.tbl_map(function(range)
      return { map_to_other_side(state.hunks, side, range[1]), map_to_other_side(state.hunks, side, range[2]) }
    end, ranges))
  end
  add_revealed(winid, ranges)
end

function _G.diffview_foldtext()
  local chunks = {}
  for _, button in ipairs(buttons) do
    table.insert(chunks, { button.label, 'DiagnosticInfo' })
    table.insert(chunks, { ' ' })
  end
  table.insert(chunks, { ('··· %d unchanged lines ···'):format(vim.v.foldend - vim.v.foldstart + 1), 'Comment' })
  return chunks
end

local function clicked_button(mouse)
  if mouse.winid == 0 or vim.wo[mouse.winid].foldtext ~= 'v:lua.diffview_foldtext()' then
    return nil
  end
  local is_fold = vim.api.nvim_win_call(mouse.winid, function()
    return vim.fn.foldclosed(mouse.line) ~= -1
  end)
  if not is_fold then
    return nil
  end
  local col = mouse.wincol - vim.fn.getwininfo(mouse.winid)[1].textoff
  local start = 1
  for _, button in ipairs(buttons) do
    local stop = start + #button.label - 1
    if col >= start and col <= stop then
      return button
    end
    start = stop + 2
  end
  return nil
end

local layouts = {
  { name = 'diff1_inline', label = 'Inline' },
  { name = 'diff2_horizontal', label = 'Side by side' },
}

function _G.diffview_set_layout(index)
  require('diffview.actions').set_layout(layouts[index].name)()
end

local function layout_winbar(current)
  local tabs = {}
  for i, layout in ipairs(layouts) do
    local text = layout.name == current and ('[' .. layout.label .. ']') or (' ' .. layout.label .. ' ')
    local hl = layout.name == current and 'DiagnosticInfo' or 'Comment'
    table.insert(tabs, ('%%%d@v:lua.diffview_set_layout@%%#%s#%s%%*%%X'):format(i, hl, text))
  end
  return ' Layout: ' .. table.concat(tabs, ' ')
end

local function install_expand_buttons()
  local inline_diff = require('diffview.scene.inline_diff')
  local base_foldexpr = inline_diff.foldexpr
  inline_diff.foldexpr = function(lnum)
    if base_foldexpr(lnum) == 0 or in_ranges(revealed[vim.api.nvim_get_current_buf()] or {}, lnum) then
      return 0
    end
    return 1
  end

  vim.keymap.set('n', '<LeftMouse>', function()
    local mouse = vim.fn.getmousepos()
    local button = clicked_button(mouse)
    if not button then
      vim.api.nvim_feedkeys(vim.keycode('<LeftMouse>'), 'n', false)
      return
    end
    reveal(mouse.winid, mouse.line, button.lines)
  end, { desc = 'Expand diffview folds by clicking their buttons' })

  vim.api.nvim_create_autocmd('User', {
    pattern = 'DiffviewViewClosed',
    callback = function()
      revealed = {}
    end,
  })
end

return {
  'dlyongemallo/diffview-plus.nvim',
  version = '*',
  main = 'diffview',
  opts = {
    hooks = {
      diff_buf_win_enter = function(_, winid, ctx)
        vim.w[winid].diffview_side = nil
        if ctx.layout_name == 'diff1_inline' then
          vim.wo[winid].foldtext = 'v:lua.diffview_foldtext()'
        elseif ctx.layout_name:match('^diff2_') then
          vim.w[winid].diffview_side = ctx.symbol
          vim.wo[winid].foldmethod = 'expr'
          vim.wo[winid].foldexpr = 'v:lua.diffview_side_foldexpr(v:lnum)'
          vim.wo[winid].foldtext = 'v:lua.diffview_foldtext()'
          vim.wo[winid].foldenable = true
          vim.wo[winid].foldlevel = 0
          vim.schedule(function()
            if vim.api.nvim_win_is_valid(winid) then
              vim.api.nvim_win_call(winid, function()
                vim.cmd('normal! zx')
              end)
            end
          end)
        end
        if ctx.layout_name == 'diff1_inline' or ctx.symbol == 'b' then
          vim.wo[winid].winbar = layout_winbar(ctx.layout_name)
        end
      end,
    },
    view = {
      default = { layout = 'diff1_inline' },
      inline = { fold_unchanged = true, deletion_highlight = 'full_width' },
    },
    keymaps = {
      view = { { 'n', 'g<C-x>', false } },
      file_panel = { { 'n', 'g<C-x>', false } },
      file_history_panel = { { 'n', 'g<C-x>', false } },
    },
  },
  config = function(_, opts)
    require('diffview').setup(opts)
    install_expand_buttons()
    local function set_delete_hl()
      vim.api.nvim_set_hl(0, 'DiffviewDiffDelete', { bg = '#43242B' })
    end
    set_delete_hl()
    vim.api.nvim_create_autocmd('ColorScheme', { callback = set_delete_hl })
  end,
  cmd = {
    'DiffviewToggle',
  },
  keys = {
    {
      '<leader>dv',
      function()
        if require('diffview.lib').get_current_view() then
          vim.cmd('DiffviewClose')
          return
        end
        local base = resolve_base()
        vim.notify('Diffview: ' .. base .. '...HEAD')
        vim.cmd('DiffviewOpen ' .. base .. '...HEAD --imply-local')
      end,
      desc = 'Diffview Toggle (PR diff vs base branch)',
    },
  },
}
