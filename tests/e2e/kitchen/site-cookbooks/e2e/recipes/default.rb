file '/tmp/littlechef-e2e.txt' do
  content <<-TXT
greeting=#{node['e2e']['greeting']}
message=#{node['e2e']['message']}
env_attr=#{node['e2e']['env_attr']}
environment=#{node.chef_environment}
colour=#{data_bag_item('e2e', 'settings')['colour']}
  TXT
end
