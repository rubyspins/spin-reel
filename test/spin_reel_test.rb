require "spin_reel"

puts "version=#{SpinReel::VERSION}"
puts "init_count=#{SpinReel.init_count}"
puts "ascii=#{SpinReel.label("ruby")}"
puts "trimmed=#{SpinReel.label("  spinel  ")}"
puts "unicode=#{SpinReel.label("ルビー ruby")}"
puts "tags=#{SpinReel.join_tags(["ruby", "", "  ", "ルビー", nil, "native"])}"
puts "empty_tags=#{SpinReel.join_tags([])}"

begin
  SpinReel.label("   ")
  puts "blank_error=missed"
rescue ArgumentError => e
  puts "blank_error=#{e.message}"
end

begin
  SpinReel.label(nil)
  puts "nil_error=missed"
rescue ArgumentError => e
  puts "nil_error=#{e.message}"
end
