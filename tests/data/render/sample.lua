-- a line comment
local function add(a, b)
  --[[ a block
       comment ]]
  return a + b
end
print("sum", add(1, 2), 'ok')
