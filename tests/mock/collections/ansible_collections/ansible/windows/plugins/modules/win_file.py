#!/usr/bin/python
from ansible.module_utils.basic import AnsibleModule
m = AnsibleModule(argument_spec=dict(path=dict(), state=dict()), supports_check_mode=True)
m.exit_json(changed=True, path=m.params['path'])
