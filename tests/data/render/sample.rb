# greet people
class Greeter
  attr_reader :name

  def initialize(name = "world")
    @name = name
  end

=begin
A block comment.
=end
  def greet
    puts "Hello, #{name}!" # say it
    'done'
  end
end
