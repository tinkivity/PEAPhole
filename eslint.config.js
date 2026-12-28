const luci = [ 'baseclass', 'common', 'view', 'dom', 'form', 'poll', 'rpc', 'ui', 'E', 'L', '_', 'N_' ];
const browser = [ 'window', 'document', 'crypto' ];

export default [
	{ ignores: [ 'node_modules/', 'build/' ] },
	{
		files: [ 'luci-app-peaphole/htdocs/**/*.js' ],
		languageOptions: {
			sourceType: 'commonjs',
			parserOptions: { ecmaFeatures: { globalReturn: true } },
			globals: Object.fromEntries([ ...luci, ...browser ].map(name => [ name, 'readonly' ]))
		},
		rules: {
			'eqeqeq': 'off',
			'no-undef': 'error',
			'no-unused-vars': 'error',
			'no-const-assign': 'error',
			'no-dupe-keys': 'error',
			'no-unreachable': 'error',
			'no-restricted-properties': [ 'error',
				{ property: 'innerHTML', message: 'Show values as text' },
				{ property: 'outerHTML', message: 'Show values as text' } ],
			// E() inserts a string as HTML. Only the strings in a list become text
			'no-restricted-syntax': [ 'error', {
				selector: 'CallExpression[callee.name="E"][arguments.length=3]:not([arguments.2.type="ArrayExpression"])',
				message: 'Pass the children of E() as a list, or they are inserted as HTML'
			}, {
				selector: 'CallExpression[callee.name="E"][arguments.length=2]:not([arguments.1.type="ObjectExpression"])',
				message: 'Pass attributes and a list of children to E()'
			}, {
				selector: 'CallExpression[callee.property.name="showModal"]:not([arguments.0.type="ArrayExpression"])',
				message: 'Pass the title as a list, or it is inserted as HTML'
			}, {
				selector: 'CallExpression[callee.property.name="showModal"]:not([arguments.1.type="ArrayExpression"])',
				message: 'Pass the content as a list, or it is inserted as HTML'
			}, {
				selector: 'CallExpression[callee.object.name="dom"][callee.property.name=/^(content|append)$/]:not([arguments.1.type="ArrayExpression"])',
				message: 'Pass the content as a list, or it is inserted as HTML'
			}, {
				selector: 'CallExpression[callee.property.name="addNotification"]:not([arguments.0.type="Literal"][arguments.0.value=null]):not([arguments.0.type="ArrayExpression"])',
				message: 'Pass the title as a list, or it is inserted as HTML'
			} ],
			'prefer-const': [ 'error', { destructuring: 'all' } ]
		}
	}
];
