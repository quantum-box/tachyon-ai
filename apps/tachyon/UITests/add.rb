require 'xcodeproj'
p = Xcodeproj::Project.open('TachyonAI.xcodeproj')
app = p.targets.find { |t| t.name == 'TachyonAI' } or raise p.targets.map(&:name).inspect
t = p.new_target(:ui_test_bundle, 'Look', :ios, '26.0')
f = p.main_group.new_group('UITests', 'UITests').new_file('LookTests.swift')
t.add_file_references([f]); t.add_dependency(app)
t.build_configurations.each { |c| c.build_settings.merge!('TEST_TARGET_NAME' => app.name, 'GENERATE_INFOPLIST_FILE' => 'YES', 'PRODUCT_BUNDLE_IDENTIFIER' => 'x.look', 'SWIFT_VERSION' => '5.0', 'PRODUCT_NAME' => 'Look') }
p.save
s = Xcodeproj::XCScheme.new; s.add_build_target(app); s.add_test_target(t); s.set_launch_target(app)
s.save_as(p.path, 'Look')
