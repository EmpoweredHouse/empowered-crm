This is a web application written using the Phoenix web framework.

## Project guidelines

- Use `mix precommit` alias when you are done with all changes and fix any pending issues
- Use the already included and available `:req` (`Req`) library for HTTP requests, **avoid** `:httpoison`, `:tesla`, and `:httpc`. Req is included by default and is the preferred HTTP client for Phoenix apps

### Phoenix v1.8 guidelines

- **Always** begin your LiveView templates with `<Layouts.app flash={@flash} ...>` which wraps all inner content
- The `MyAppWeb.Layouts` module is aliased in the `my_app_web.ex` file, so you can use it without needing to alias it again
- Anytime you run into errors with no `current_scope` assign:
  - You failed to follow the Authenticated Routes guidelines, or you failed to pass `current_scope` to `<Layouts.app>`
  - **Always** fix the `current_scope` error by moving your routes to the proper `live_session` and ensure you pass `current_scope` as needed
- Phoenix v1.8 moved the `<.flash_group>` component to the `Layouts` module. You are **forbidden** from calling `<.flash_group>` outside of the `layouts.ex` module
- Out of the box, `core_components.ex` imports an `<.icon name="hero-x-mark" class="w-5 h-5"/>` component for hero icons. **Always** use the `<.icon>` component for icons, **never** use `Heroicons` modules or similar
- **Always** use the imported `<.input>` component for form inputs from `core_components.ex` when available. `<.input>` is imported and using it will save steps and prevent errors
- If you override the default input classes (`<.input class="myclass px-2 py-1 rounded-lg">)`) class with your own values, no default classes are inherited, so your
custom classes must fully style the input

### JS and CSS guidelines

- **Use Tailwind CSS classes and custom CSS rules** to create polished, responsive, and visually stunning interfaces.
- Tailwindcss v4 **no longer needs a tailwind.config.js** and uses a new import syntax in `app.css`:

      @import "tailwindcss" source(none);
      @source "../css";
      @source "../js";
      @source "../../lib/my_app_web";

- **Always use and maintain this import syntax** in the app.css file for projects generated with `phx.new`
- **Never** use `@apply` when writing raw css
- **Always** manually write your own tailwind-based components instead of using daisyUI for a unique, world-class design
- Out of the box **only the app.js and app.css bundles are supported**
  - You cannot reference an external vendor'd script `src` or link `href` in the layouts
  - You must import the vendor deps into app.js and app.css to use them
  - **Never write inline <script>custom js</script> tags within templates**

### UI/UX & design guidelines

- **Produce world-class UI designs** with a focus on usability, aesthetics, and modern design principles
- Implement **subtle micro-interactions** (e.g., button hover effects, and smooth transitions)
- Ensure **clean typography, spacing, and layout balance** for a refined, premium look
- Focus on **delightful details** like hover effects, loading states, and smooth page transitions


<!-- usage-rules-start -->

<!-- phoenix:elixir-start -->
## Elixir guidelines

- Elixir lists **do not support index based access via the access syntax**

  **Never do this (invalid)**:

      i = 0
      mylist = ["blue", "green"]
      mylist[i]

  Instead, **always** use `Enum.at`, pattern matching, or `List` for index based list access, ie:

      i = 0
      mylist = ["blue", "green"]
      Enum.at(mylist, i)

- Elixir variables are immutable, but can be rebound, so for block expressions like `if`, `case`, `cond`, etc
  you *must* bind the result of the expression to a variable if you want to use it and you CANNOT rebind the result inside the expression, ie:

      # INVALID: we are rebinding inside the `if` and the result never gets assigned
      if connected?(socket) do
        socket = assign(socket, :val, val)
      end

      # VALID: we rebind the result of the `if` to a new variable
      socket =
        if connected?(socket) do
          assign(socket, :val, val)
        end

- **Never** nest multiple modules in the same file as it can cause cyclic dependencies and compilation errors
- **Never** use map access syntax (`changeset[:field]`) on structs as they do not implement the Access behaviour by default. For regular structs, you **must** access the fields directly, such as `my_struct.field` or use higher level APIs that are available on the struct if they exist, `Ecto.Changeset.get_field/2` for changesets
- Elixir's standard library has everything necessary for date and time manipulation. Familiarize yourself with the common `Time`, `Date`, `DateTime`, and `Calendar` interfaces by accessing their documentation as necessary. **Never** install additional dependencies unless asked or for date/time parsing (which you can use the `date_time_parser` package)
- Don't use `String.to_atom/1` on user input (memory leak risk)
- Predicate function names should not start with `is_` and should end in a question mark. Names like `is_thing` should be reserved for guards
- Elixir's builtin OTP primitives like `DynamicSupervisor` and `Registry`, require names in the child spec, such as `{DynamicSupervisor, name: MyApp.MyDynamicSup}`, then you can use `DynamicSupervisor.start_child(MyApp.MyDynamicSup, child_spec)`
- Use `Task.async_stream(collection, callback, options)` for concurrent enumeration with back-pressure. The majority of times you will want to pass `timeout: :infinity` as option

## Mix guidelines

- Read the docs and options before using tasks (by using `mix help task_name`)
- To debug test failures, run tests in a specific file with `mix test test/my_test.exs` or run all previously failed tests with `mix test --failed`
- `mix deps.clean --all` is **almost never needed**. **Avoid** using it unless you have good reason

## Test guidelines

- **Always use `start_supervised!/1`** to start processes in tests as it guarantees cleanup between tests
- **Avoid** `Process.sleep/1` and `Process.alive?/1` in tests
  - Instead of sleeping to wait for a process to finish, **always** use `Process.monitor/1` and assert on the DOWN message:

      ref = Process.monitor(pid)
      assert_receive {:DOWN, ^ref, :process, ^pid, :normal}

   - Instead of sleeping to synchronize before the next call, **always** use `_ = :sys.get_state/1` to ensure the process has handled prior messages
<!-- phoenix:elixir-end -->

<!-- phoenix:phoenix-start -->
## Phoenix guidelines

- Remember Phoenix router `scope` blocks include an optional alias which is prefixed for all routes within the scope. **Always** be mindful of this when creating routes within a scope to avoid duplicate module prefixes.

- You **never** need to create your own `alias` for route definitions! The `scope` provides the alias, ie:

      scope "/admin", AppWeb.Admin do
        pipe_through :browser

        live "/users", UserLive, :index
      end

  the UserLive route would point to the `AppWeb.Admin.UserLive` module

- `Phoenix.View` no longer is needed or included with Phoenix, don't use it
<!-- phoenix:phoenix-end -->

<!-- phoenix:ecto-start -->
## Ecto Guidelines

- **Always** preload Ecto associations in queries when they'll be accessed in templates, ie a message that needs to reference the `message.user.email`
- Remember `import Ecto.Query` and other supporting modules when you write `seeds.exs`
- `Ecto.Schema` fields always use the `:string` type, even for `:text`, columns, ie: `field :name, :string`
- `Ecto.Changeset.validate_number/2` **DOES NOT SUPPORT the `:allow_nil` option**. By default, Ecto validations only run if a change for the given field exists and the change value is not nil, so such as option is never needed
- You **must** use `Ecto.Changeset.get_field(changeset, :field)` to access changeset fields
- Fields which are set programmatically, such as `user_id`, must not be listed in `cast` calls or similar for security purposes. Instead they must be explicitly set when creating the struct
- **Always** invoke `mix ecto.gen.migration migration_name_using_underscores` when generating migration files, so the correct timestamp and conventions are applied
<!-- phoenix:ecto-end -->

<!-- phoenix:html-start -->
## Phoenix HTML guidelines

- Phoenix templates **always** use `~H` or .html.heex files (known as HEEx), **never** use `~E`
- **Always** use the imported `Phoenix.Component.form/1` and `Phoenix.Component.inputs_for/1` function to build forms. **Never** use `Phoenix.HTML.form_for` or `Phoenix.HTML.inputs_for` as they are outdated
- When building forms **always** use the already imported `Phoenix.Component.to_form/2` (`assign(socket, form: to_form(...))` and `<.form for={@form} id="msg-form">`), then access those forms in the template via `@form[:field]`
- **Always** add unique DOM IDs to key elements (like forms, buttons, etc) when writing templates, these IDs can later be used in tests (`<.form for={@form} id="product-form">`)
- For "app wide" template imports, you can import/alias into the `my_app_web.ex`'s `html_helpers` block, so they will be available to all LiveViews, LiveComponent's, and all modules that do `use MyAppWeb, :html` (replace "my_app" by the actual app name)

- Elixir supports `if/else` but **does NOT support `if/else if` or `if/elsif`**. **Never use `else if` or `elseif` in Elixir**, **always** use `cond` or `case` for multiple conditionals.

  **Never do this (invalid)**:

      <%= if condition do %>
        ...
      <% else if other_condition %>
        ...
      <% end %>

  Instead **always** do this:

      <%= cond do %>
        <% condition -> %>
          ...
        <% condition2 -> %>
          ...
        <% true -> %>
          ...
      <% end %>

- HEEx require special tag annotation if you want to insert literal curly's like `{` or `}`. If you want to show a textual code snippet on the page in a `<pre>` or `<code>` block you *must* annotate the parent tag with `phx-no-curly-interpolation`:

      <code phx-no-curly-interpolation>
        let obj = {key: "val"}
      </code>

  Within `phx-no-curly-interpolation` annotated tags, you can use `{` and `}` without escaping them, and dynamic Elixir expressions can still be used with `<%= ... %>` syntax

- HEEx class attrs support lists, but you must **always** use list `[...]` syntax. You can use the class list syntax to conditionally add classes, **always do this for multiple class values**:

      <a class={[
        "px-2 text-white",
        @some_flag && "py-5",
        if(@other_condition, do: "border-red-500", else: "border-blue-100"),
        ...
      ]}>Text</a>

  and **always** wrap `if`'s inside `{...}` expressions with parens, like done above (`if(@other_condition, do: "...", else: "...")`)

  and **never** do this, since it's invalid (note the missing `[` and `]`):

      <a class={
        "px-2 text-white",
        @some_flag && "py-5"
      }> ...
      => Raises compile syntax error on invalid HEEx attr syntax

- **Never** use `<% Enum.each %>` or non-for comprehensions for generating template content, instead **always** use `<%= for item <- @collection do %>`
- HEEx HTML comments use `<%!-- comment --%>`. **Always** use the HEEx HTML comment syntax for template comments (`<%!-- comment --%>`)
- HEEx allows interpolation via `{...}` and `<%= ... %>`, but the `<%= %>` **only** works within tag bodies. **Always** use the `{...}` syntax for interpolation within tag attributes, and for interpolation of values within tag bodies. **Always** interpolate block constructs (if, cond, case, for) within tag bodies using `<%= ... %>`.

  **Always** do this:

      <div id={@id}>
        {@my_assign}
        <%= if @some_block_condition do %>
          {@another_assign}
        <% end %>
      </div>

  and **Never** do this – the program will terminate with a syntax error:

      <%!-- THIS IS INVALID NEVER EVER DO THIS --%>
      <div id="<%= @invalid_interpolation %>">
        {if @invalid_block_construct do}
        {end}
      </div>
<!-- phoenix:html-end -->

<!-- phoenix:liveview-start -->
## Phoenix LiveView guidelines

- **Never** use the deprecated `live_redirect` and `live_patch` functions, instead **always** use the `<.link navigate={href}>` and  `<.link patch={href}>` in templates, and `push_navigate` and `push_patch` functions LiveViews
- **Avoid LiveComponent's** unless you have a strong, specific need for them
- LiveViews should be named like `AppWeb.WeatherLive`, with a `Live` suffix. When you go to add LiveView routes to the router, the default `:browser` scope is **already aliased** with the `AppWeb` module, so you can just do `live "/weather", WeatherLive`

### LiveView streams

- **Always** use LiveView streams for collections for assigning regular lists to avoid memory ballooning and runtime termination with the following operations:
  - basic append of N items - `stream(socket, :messages, [new_msg])`
  - resetting stream with new items - `stream(socket, :messages, [new_msg], reset: true)` (e.g. for filtering items)
  - prepend to stream - `stream(socket, :messages, [new_msg], at: -1)`
  - deleting items - `stream_delete(socket, :messages, msg)`

- When using the `stream/3` interfaces in the LiveView, the LiveView template must 1) always set `phx-update="stream"` on the parent element, with a DOM id on the parent element like `id="messages"` and 2) consume the `@streams.stream_name` collection and use the id as the DOM id for each child. For a call like `stream(socket, :messages, [new_msg])` in the LiveView, the template would be:

      <div id="messages" phx-update="stream">
        <div :for={{id, msg} <- @streams.messages} id={id}>
          {msg.text}
        </div>
      </div>

- LiveView streams are *not* enumerable, so you cannot use `Enum.filter/2` or `Enum.reject/2` on them. Instead, if you want to filter, prune, or refresh a list of items on the UI, you **must refetch the data and re-stream the entire stream collection, passing reset: true**:

      def handle_event("filter", %{"filter" => filter}, socket) do
        # re-fetch the messages based on the filter
        messages = list_messages(filter)

        {:noreply,
         socket
         |> assign(:messages_empty?, messages == [])
         # reset the stream with the new messages
         |> stream(:messages, messages, reset: true)}
      end

- LiveView streams *do not support counting or empty states*. If you need to display a count, you must track it using a separate assign. For empty states, you can use Tailwind classes:

      <div id="tasks" phx-update="stream">
        <div class="hidden only:block">No tasks yet</div>
        <div :for={{id, task} <- @streams.tasks} id={id}>
          {task.name}
        </div>
      </div>

  The above only works if the empty state is the only HTML block alongside the stream for-comprehension.

- When updating an assign that should change content inside any streamed item(s), you MUST re-stream the items
  along with the updated assign:

      def handle_event("edit_message", %{"message_id" => message_id}, socket) do
        message = Chat.get_message!(message_id)
        edit_form = to_form(Chat.change_message(message, %{content: message.content}))

        # re-insert message so @editing_message_id toggle logic takes effect for that stream item
        {:noreply,
         socket
         |> stream_insert(:messages, message)
         |> assign(:editing_message_id, String.to_integer(message_id))
         |> assign(:edit_form, edit_form)}
      end

  And in the template:

      <div id="messages" phx-update="stream">
        <div :for={{id, message} <- @streams.messages} id={id} class="flex group">
          {message.username}
          <%= if @editing_message_id == message.id do %>
            <%!-- Edit mode --%>
            <.form for={@edit_form} id="edit-form-#{message.id}" phx-submit="save_edit">
              ...
            </.form>
          <% end %>
        </div>
      </div>

- **Never** use the deprecated `phx-update="append"` or `phx-update="prepend"` for collections

### LiveView JavaScript interop

- Remember anytime you use `phx-hook="MyHook"` and that JS hook manages its own DOM, you **must** also set the `phx-update="ignore"` attribute
- **Always** provide an unique DOM id alongside `phx-hook` otherwise a compiler error will be raised

LiveView hooks come in two flavors, 1) colocated js hooks for "inline" scripts defined inside HEEx,
and 2) external `phx-hook` annotations where JavaScript object literals are defined and passed to the `LiveSocket` constructor.

#### Inline colocated js hooks

**Never** write raw embedded `<script>` tags in heex as they are incompatible with LiveView.
Instead, **always use a colocated js hook script tag (`:type={Phoenix.LiveView.ColocatedHook}`)
when writing scripts inside the template**:

    <input type="text" name="user[phone_number]" id="user-phone-number" phx-hook=".PhoneNumber" />
    <script :type={Phoenix.LiveView.ColocatedHook} name=".PhoneNumber">
      export default {
        mounted() {
          this.el.addEventListener("input", e => {
            let match = this.el.value.replace(/\D/g, "").match(/^(\d{3})(\d{3})(\d{4})$/)
            if(match) {
              this.el.value = `${match[1]}-${match[2]}-${match[3]}`
            }
          })
        }
      }
    </script>

- colocated hooks are automatically integrated into the app.js bundle
- colocated hooks names **MUST ALWAYS** start with a `.` prefix, i.e. `.PhoneNumber`

#### External phx-hook

External JS hooks (`<div id="myhook" phx-hook="MyHook">`) must be placed in `assets/js/` and passed to the
LiveSocket constructor:

    const MyHook = {
      mounted() { ... }
    }
    let liveSocket = new LiveSocket("/live", Socket, {
      hooks: { MyHook }
    });

#### Pushing events between client and server

Use LiveView's `push_event/3` when you need to push events/data to the client for a phx-hook to handle.
**Always** return or rebind the socket on `push_event/3` when pushing events:

    # re-bind socket so we maintain event state to be pushed
    socket = push_event(socket, "my_event", %{...})

    # or return the modified socket directly:
    def handle_event("some_event", _, socket) do
      {:noreply, push_event(socket, "my_event", %{...})}
    end

Pushed events can then be picked up in a JS hook with `this.handleEvent`:

    mounted() {
      this.handleEvent("my_event", data => console.log("from server:", data));
    }

Clients can also push an event to the server and receive a reply with `this.pushEvent`:

    mounted() {
      this.el.addEventListener("click", e => {
        this.pushEvent("my_event", { one: 1 }, reply => console.log("got reply from server:", reply));
      })
    }

Where the server handled it via:

    def handle_event("my_event", %{"one" => 1}, socket) do
      {:reply, %{two: 2}, socket}
    end

### LiveView tests

- `Phoenix.LiveViewTest` module and `LazyHTML` (included) for making your assertions
- Form tests are driven by `Phoenix.LiveViewTest`'s `render_submit/2` and `render_change/2` functions
- Come up with a step-by-step test plan that splits major test cases into small, isolated files. You may start with simpler tests that verify content exists, gradually add interaction tests
- **Always reference the key element IDs you added in the LiveView templates in your tests** for `Phoenix.LiveViewTest` functions like `element/2`, `has_element/2`, selectors, etc
- **Never** tests again raw HTML, **always** use `element/2`, `has_element/2`, and similar: `assert has_element?(view, "#my-form")`
- Instead of relying on testing text content, which can change, favor testing for the presence of key elements
- Focus on testing outcomes rather than implementation details
- Be aware that `Phoenix.Component` functions like `<.form>` might produce different HTML than expected. Test against the output HTML structure, not your mental model of what you expect it to be
- When facing test failures with element selectors, add debug statements to print the actual HTML, but use `LazyHTML` selectors to limit the output, ie:

      html = render(view)
      document = LazyHTML.from_fragment(html)
      matches = LazyHTML.filter(document, "your-complex-selector")
      IO.inspect(matches, label: "Matches")

### Form handling

#### Creating a form from params

If you want to create a form based on `handle_event` params:

    def handle_event("submitted", params, socket) do
      {:noreply, assign(socket, form: to_form(params))}
    end

When you pass a map to `to_form/1`, it assumes said map contains the form params, which are expected to have string keys.

You can also specify a name to nest the params:

    def handle_event("submitted", %{"user" => user_params}, socket) do
      {:noreply, assign(socket, form: to_form(user_params, as: :user))}
    end

#### Creating a form from changesets

When using changesets, the underlying data, form params, and errors are retrieved from it. The `:as` option is automatically computed too. E.g. if you have a user schema:

    defmodule MyApp.Users.User do
      use Ecto.Schema
      ...
    end

And then you create a changeset that you pass to `to_form`:

    %MyApp.Users.User{}
    |> Ecto.Changeset.change()
    |> to_form()

Once the form is submitted, the params will be available under `%{"user" => user_params}`.

In the template, the form form assign can be passed to the `<.form>` function component:

    <.form for={@form} id="todo-form" phx-change="validate" phx-submit="save">
      <.input field={@form[:field]} type="text" />
    </.form>

Always give the form an explicit, unique DOM ID, like `id="todo-form"`.

#### Avoiding form errors

**Always** use a form assigned via `to_form/2` in the LiveView, and the `<.input>` component in the template. In the template **always access forms this**:

    <%!-- ALWAYS do this (valid) --%>
    <.form for={@form} id="my-form">
      <.input field={@form[:field]} type="text" />
    </.form>

And **never** do this:

    <%!-- NEVER do this (invalid) --%>
    <.form for={@changeset} id="my-form">
      <.input field={@changeset[:field]} type="text" />
    </.form>

- You are FORBIDDEN from accessing the changeset in the template as it will cause errors
- **Never** use `<.form let={f} ...>` in the template, instead **always use `<.form for={@form} ...>`**, then drive all form references from the form assign as in `@form[:field]`. The UI should **always** be driven by a `to_form/2` assigned in the LiveView module that is derived from a changeset
<!-- phoenix:liveview-end -->

<!-- usage-rules-end -->

## Retrying a CRM command

Use `CrmWeb.ContractCall.command(socket, name, input, key)` for a retryable submission.
Give each form a fresh UUID, retain it across retries and reconnects, and replace it after
acceptance. Keep the key separate from command fields. Pass the socket or session on each
attempt so the current sign-in and grants are checked. The three-argument call generates
a fresh key on every call.

EHOS returns the first accepted receipt with `duplicate: true` for the same subject, key and
command, even if editable fields change. A different command cannot reuse that key.
The helper checks supplied aggregate identities against the receipt and checks the linked
record on task and note links and unlinks. Creation has no linked record in its receipt.
A form that creates and links must bind the original subject and record to the submission
across reconnects and keep separate keys for the two commands.

### Recovering a task or note on a record

On a company, person or opportunity, `CrmWeb.RecordSubmission` checks both grants
before creating a task or note. Each command reads the session again. The encrypted
token binds both keys to the member, operation and original record. A refused creation
leaves the entered fields available for correction. If creation succeeds and the link
fails, **Retry link** uses the saved ID from the receipt and requires only the link
grant. A confirmed submission gets a new form with new keys.

The browser tab saves a separate token for each operation and record in session
storage before sending the form and removes only that token on confirmation.
Reconnecting restores both pending steps without issuing a command. Switch between
Notes and Tasks to finish each one. After a lost reply, retry with the original
details. LiveView recovers the visible form on reconnect. A full reload can require
re-entry because neither token contains form text. Phoenix filters titles, bodies, due dates
and submission tokens from event logs while retaining task and note IDs. If the tab is closed or the token expires
after a day, check Notes or Tasks for the saved item and link it from its page
before adding another.

A refused first creation clears the browser’s pending token and leaves the fields
available for correction. After a lost reply, the browser keeps the token until
confirmation because the original creation may already have succeeded. Retrying
cannot edit a saved item. If the create grant is lost before its receipt reaches
the browser, check Tasks or Notes and link the existing item from its page with
the link grant. A received creation receipt still supports **Retry link** directly.

## Task views and counts

The task list and board share [one page](../lib/crm/tasks/page_tasks.ex).
Each read requires direct, unrestricted page, list and find grants, including
when a member follows an old Mine link. Creation has its own grant.
One repeatable snapshot and one Warsaw window cover every count and item.
Literal, case-insensitive search of titles and Markdown bodies (128 UTF-8 bytes
maximum) and status narrow the five overlapping active totals before tab
selection. Trash is separate. The selected total equals the sum of the six
deadline groups plus restricted assignments, or the three status counts plus
restricted assignments. A completed task stays in its assignee’s view.

Deadline groups precede the chosen column order. Task identity breaks ties
internally. The default is 25 items, up to 100. Empty pages retain totals.
Beyond 1,000 pages the list shows the limit and offers larger pages or narrower
filters. Invalid input or unverifiable access clears rows and totals. Retry
refreshes the credential and reads again without repeating a command.

[Link verification](../lib/crm/tasks/page_access.ex) requires direct, unrestricted
list and find permission for every linked type. These grants cover every ID of
that type. A link can name a destroyed record or an ID that never existed, so
requiring a matching row would block unrelated tasks indefinitely. Absence
grants nothing. The page returns no linked content and infers no restriction.

The typed link lists must match the task’s indexed IDs. The task and three
directory projections must be running inline on the same snapshot. EHOS manual
mode projects inline before registration. Incomplete registration, stale or
rebuilding projections and missing or scoped grants withhold rows and counts.
Retry checks access again without changing the links.
Assignment alone grants no access. GRO-277 must supply confirmed restriction,
hiding and restoration decisions here and verify them against real changes
before restricted access is accepted. Until then only synthetic checks exercise
those outcomes. A confirmed restriction contributes only to the assignee’s
unfiltered My Tasks and, when unfinished and late, Overdue. Its neutral section
follows readable rows within the same page limit, ordered by deadline with
undated entries last. It discloses no task identity, text, status or actions.
Owner identity and delegation remain gated by GRO-69.

## Task preview and quick entry

A task title or a clickable list cell opens `?preview=<id>` and focuses Close.
If the member moves focus while the preview loads, the chosen control keeps
focus, even when the list replaces its rows or the member returns to the title.
The workspace preserves the Move menu’s open or closed state. If focus is lost,
it restores the same enabled destination on the same task, then falls back to
Move or the task title if permissions or status changed. Recovery sends no move.
Close keeps the filters, order and page, returning focus to the title, a
surviving row or search.
Changing the search, filters, sort, page, view or layout clears the preview.
Focus stays on the control that triggered navigation when it remains available.
[TaskPreview](../lib/crm_web/task_preview.ex) reads the page and the selected
active task on one snapshot with refreshed credentials. The selection can fall
outside the filter. A failed page check withholds the preview even when the task
lookup would succeed. Anonymous restricted entries cannot authorize a preview.
Only rows and cards on the current page supply move controls.

On the [task workspace](../integration/task_shortcuts_test.js), J and K move
between readable titles in rendered order without crossing a page boundary.
Enter activates the focused control. X uses the focused row or card’s Complete
or Reopen button. B switches layouts with the same filters and page. N opens
quick entry or refocuses its draft. The browser’s character shortcut preference
applies to these letters. Fields, composition and dialogs keep their own keys.

Escape closes an open move menu first. Outside fields it cancels quick entry
or closes the preview. If a pager link disappears, focus moves to a surviving
page control. A removed task yields focus to the title at its position, then
the previous title, then search or Retry. A later focus choice takes priority.

Each distinct typed link gets one lookup. Missing or deleted targets have no
link or identifier in the panel. Unavailable history is distinct from an empty
timeline. The full page opens from the panel header.

Quick entry defaults to **Me**. Choose **Unassigned** to clear the assignee.
A title alone is enough. An open draft retains its choice and encrypted
submission key through refusal and reconnect. A non-text field blocks creation.
The form keeps the previous value for that field and the other valid edits.
An explicit retry checks the
original creation, including the assignee. The [Chromium regression](../integration/task_preview_browser_test.exs)
drops accepted replies and checks both identical and changed retries.

## Moving a task

The list and board share filters, order and pagination. A column's number covers all
matching pages. Its cards are the matching subset of this page. Use **Move** on a
card, row, detail page or record tab. Dragging a card invokes the same destination
button. A refusal reloads the current view, including changes by another member.

[TaskMove](../lib/crm_web/task_move.ex) binds the signed-in member, surface, task,
destination, original status event and retry key in an encrypted submission.
[StatusHistory](../lib/crm/tasks/status_history.ex) verifies readable streams in a
batch on the read snapshot. PostgreSQL checks stream order and returns at most
two events per task, the current status marker and the last open status.
Missing or inconsistent evidence hides moves. Creation
and each status change advance the marker. Editing a deadline or changing links
leaves it alone. A stale move fails even after a return to the displayed status.

The tab retains an unconfirmed submission for an explicit retry. Reconnecting
recovers a draft without sending a status command. Retry checks the original
event, even if a colleague has since moved the task. Dismissing an uncertain
submission cannot undo it. Check the current task before making another move.
After a day the submission expires.

### Decisions

Reopening uses the last recorded open status. Only a task created Done with no
open history falls back to To Do. Earlier transitions replay as recorded.
The current assignee, links and deadline survive, including changes made while
Done. An expired deadline immediately counts as overdue again. EHOS records the
member acting independently of assignment.

API and workflow callers may omit `expected_status_event_id` and retain their
previous concurrency behavior. Public reads and HTTP receipts expose no marker.
Every caller must use the correct reopening destination. Before release, inventory
active saved workflow versions with fixed open destinations and notify their owners.
A fixed To Do step after completion from In Progress fails with
`reopen_to_prior_status` without appending an event. Ship the controls and decider
together and drain old nodes before relying on enforcement. Older handlers can
accept a stale request.

## Task deadlines

A calendar day stores its date as midnight UTC with `due_kind: calendar_day`.
The task becomes overdue at the next Europe/Warsaw midnight, including weekends
and 23- or 25-hour days. An `instant` becomes overdue strictly after its timestamp.
An untagged timestamp stays an instant. Midnight UTC alone cannot prove that the
author meant a date, so the UI flags that ambiguity and preserves the original
value. No history is rewritten. The [classifier](../lib/crm/tasks/deadline.ex)
uses one Warsaw calendar snapshot per list. Done takes precedence, undated
tasks never expire and the next seven days run from tomorrow through day seven.
Lists sort by the effective boundary, then task ID, with undated tasks last.

The raw `edit_task` command replaces the editable fields. Omission decodes as
null. Resend both `due_at` and `due_kind` unchanged on a title edit, including
fractional seconds and any absent kind. Send both null to clear. Workflow edits
that omit both fields carry forward the stored pair under the append lock.
If the task row is missing or the projection is rebuilding, the step fails before
writing. Retry after the projection catches up.

The task form sends title and body through the EHOS form decoder. The page supplies
the task identity, assignment and deadline as command data. A single deadline input
sets both the timestamp and its kind. Only the form knows whether the member
entered a date or midnight as an exact instant.
Forms accept dates, and the task editor also accepts ISO timestamps with a
required offset, for example `2026-12-18T14:30:00+01:00`. Exact times display
in UTC. A blank deadline clears both fields. Retry an unconfirmed submission
with its original key and fields. Task form tokens expire after one day.
After expiry, check Tasks for the original before opening a fresh form.

If the task cannot be read after an edit or assignment, the detail page
returns to the list with the command result. It does not repeat the write.

When a reply is lost, [TaskForm](../lib/crm_web/task_form.ex) compares the retry
with the original creation or edit event. Another member may have changed the
task since then. Equivalent offsets and fractional precision describe the same
instant, but a calendar day differs from an instant at midnight. A changed
retry leaves the earlier submission intact. Review a retained edit draft and
press Save again to submit a new edit. For a creation, open the original task
if it is active and readable. On a record, **Retry link** confirms only the
original link with its own key and the saved task ID. It cannot apply edits
or create another task.

## Opportunities table

On a phone, the table scrolls horizontally within the page. Keyboard focus brings
the whole **Preview calculations** button into view because the browser can leave
just its edge visible. The [signed-in browser check](../integration/opportunities_browser_test.exs)
covers touch scrolling, keyboard focus and the accessible Actions heading with
built assets and Playwright Chromium. Set `DIRECTORY_SHOTS` for synthetic captures.

## Opportunity follow-ups

The preview identifies the deal by name and ID. It shows tasks whose opportunity IDs include
that deal, even without calculation access. Reopen it to see current status, assignee and
deadline without waiting for the timeline. A task without a title opens through **Untitled task**.

Choose **Me** and a deadline. If creation is refused, correct the fields in the open preview.
It keeps the draft and submission keys for that member and deal until success or dismissal.
The tab stores only an encrypted submission token for recovery, never the draft text.

After a lost reply, reopen the same deal in the same tab and retry with the original details.
Reconnecting issues no command. Once creation is confirmed, **Retry link only** checks the
current assignee and access to existing and intended links, then uses the original task and
link key. A retry leaves a deliberately removed link alone.

## Creating an opportunity

The table and board bind each new form to its editor and a fresh submission key.
The board keeps that key when it recovers a draft. After a lost reply, submitting
the unchanged form returns the original opportunity. A different retry keeps the
draft and warns that the changes were not saved. Open a new form for a second deal.

## Reading a record tab

Company, person and opportunity tabs and standalone Files render an empty state only
when the contract returns an empty list. A missing grant hides the tab or section.
A refused refresh drops stale rows and selects the first remaining readable tab.
If none remain, the tab strip disappears. A meeting file refusal leaves the parent
record’s Files tab available. Reload the page after a grant is restored to refresh
previously refused tabs. An ended session offers sign-in, and a
temporary failure offers **Try again**. Retry reads the open panel with a fresh actor
and the server's target and trash selection. It never submits a form or repeats a command.

## Companies and People directory controls

Search, trash, filters, sort and paging run through the [directory queries](data-model.md#company-pages).
The toolbar shows the number on this page. A full page needs a bounded look ahead
before enabling Next. Membership and order changes restart at page one. Fields
keeps the name link available for keyboard preview. Search companies by name,
or use **Filter → Domain → contains** for a domain. A group applies as a whole.
Cancel discards edits. Revenue comparisons require an explicit currency and at
most six decimal places.

People resolves labels for visible IDs and searches company choices in batches
under the member’s company page, list and find grants. A missing grant hides
company controls on a fresh list. If an existing selection depends on lost
access, the list pauses. Retry reads the same selection with current permissions.
Reset deliberately returns to the default list. Neither action repeats a command.

### Returning from a record

Enter or a click opens a preview. Escape and Close restore the name link that
opened it. A preview loaded directly falls back to the search control. Previous
and Next follow the applied directory order across pages, regardless of board,
calendar or local table grouping. A row click binds the position before the
list refreshes. Direct records and previews opened without a row position
have no neighbors, even when the record happens to be visible.

The server binds only the activated row. The browser pushes its positioned
URL once, so Back returns to the list and Forward restores the same preview.
Previous and Next keep keyboard focus while the control remains available.
A second Enter continues across page breaks. At the first or last result,
if the focused link disappears, focus moves to the preview navigation region.
It describes the boundary and ignores Enter. Tab reaches the remaining link
and Escape closes the preview. The [Chromium regression](../integration/directory_navigation_test.js)
checks both directions with immediate and delayed replies.

During a row lookup, patch, Back or Forward, the directory keeps the latest
row, Close or neighbor action. It follows the current link after the matching
reply updates the panel. A neighbor step uses the newly displayed record.
An immediate switch via Close replaces the intermediate closed entry, so Back
returns to the previous preview. A new history traversal or directory change,
a disconnect or removal of the target cancels a queued action.

When a preview leaves its page, the list replaces the preview history entry
with a return to the same results. Reload, Retry and reconnect resolve that
position again. An expired position still pauses the list. An independent
preview keeps its own record lookup even outside the filter.

On a full record, every interaction checks the actor, record access, position,
view revision and permitted fields. Editing a draft leaves the neighbor links
in place only while those checks pass. Opening a destination, saving a change,
retrying or receiving the periodic refresh resolves the results again.

A change to just the Companies or People paging grants keeps the open form
if the same member can still read the record. The page uses the renewed
credential for reads and saves. Without paging access it hides the return
link and neighbors, including on a direct visit. Restoring access only
restores neighbors after the page validates the view and position again.
A different identity, changed scopes or any other grant change closes
access to the open record.

A modified or middle click on a table name follows the native link in a
separate tab without activating the cell underneath it. The original tab
keeps its preview, focus, selection and grouping.

[DirectoryNavigation](../lib/crm_web/directory_navigation.ex) pairs a
[temporary view](#temporary-links) with a separate encrypted position bound to
that view, session, member, directory, revision and record ID. The position
holds the page, offset and adjacent IDs. Each destination checks its own
record access and resolves the list again. A lost reference or changed view
offers Retry and explicit reopening. Retry only reads. Local grouping,
selection, drafts and explanations stay out of both references.

The breadcrumb and browser Back from the full record return to the results.
After a change to totals the table first recalculates on page one. A deliberate
return then checks the original page and at most one page on each side under
the new totals. Focus follows the record ID, then the next surviving match,
then the preceding match or the list heading. A record moved farther away
than that window uses the same fallback. The browser remembers the scroll
offset under an opaque reference and brings the focused link into view.

Run [the signed-in navigation check](../integration/directory_navigation_browser_test.exs)
with built assets and Playwright Chromium available to Node. Set
`DIRECTORY_SHOTS` to an existing private directory for synthetic screenshots.

### Companies table

**Group by** offers one visible field at a time. Grouping starts on page one
and keeps the directory order within each group. A booking or currency change
refreshes totals with the first permitted grouping choice. Owner headings
collapse spacing and omit formatting controls for readability. Ordinary ASCII
names such as **Jo Smith** stand alone. Non-ASCII characters, unusual spacing,
control characters, literal backslashes and punctuation outside the plain name
format trigger a separate quoted ASCII ID even when no similar owner is on the
page. The ID uses JSON escapes, so a nonbreaking space appears as `\u00A0` and a
literal backslash as `\\`. **Blank owner ID** marks an assigned ID whose label
is empty after cleanup. **Unassigned** alone means no owner. Either phrase
as a literal owner ID always carries the quoted ID.

Industry headings show the full path, archival status and stable industry ID
even if a similar name appears only on another page. Invisible characters can
make distinct names look identical. **Unknown (no assignment)** marks a missing
industry. An industry named **Unknown** carries its ID like any other.

Grouping stays local to the table.
Neither grouping nor checked rows enter a saved view. The heading counts rows
on this page. [Group and footer totals](reporting.md#company-groups-and-footer)
cover all matches, including other pages.

The header checkbox selects this page and shows a mixed state for a partial
selection. Space toggles a focused checkbox. Enter on a company name opens
its preview without changing the selection. The server checks the current
view, grants, page membership and selection generation on each toggle and
refresh. Changing the applied criteria, sort, page, grouping, layout or view
clears the selection, as does a restart or access change.

**Main contact** requires the selection query and unrestricted list and find
access to both directories. For each active row the table reads the explicit
selection and checks that the selected person still works there and is active.
Only a returned empty selection means unassigned. A failed lookup shows
unavailable. The table omits the column in trash or without access.

Run the [signed-in directory check](../integration/directory_browser_test.exs)
with test assets built and Playwright Chromium available to Node. It exercises
selection, preview, grouping and mixed currencies at desktop and phone widths.

### People preview

[PersonPreview](../lib/crm_web/person_preview.ex) reads ownership once per distinct person
on the page and in the preview (at most 26). One active-person batch supplies the
viewer’s [last contact and import coverage](data-model.md#rules-worth-knowing).
A visible date can coexist with unavailable coverage. Only a successful ownership
lookup with no owner means unassigned. Refresh replaces the details under current
grants. These fields never enter saved definitions or change page membership.

Only an active, unerased person’s explicit Point of contact relationships appear.
The [query](../lib/crm/opportunities/opportunities_of_person.ex) requires unrestricted
member permission for the query and both list and find grants for people and
opportunities. It excludes trash at every stage. Pages hold 25 rows in ascending
name order, null names last, then ascending opportunity ID. Omitting the page
selects 1. Integers outside 1–1,000 return no rows and malformed pages return 422.
Changing people resets opportunity paging. Close and Escape return to the opening
name link or a safe directory control for a direct visit. Check all layouts with
`mix test integration/person_preview_browser_test.exs` after building assets.

### Directory boards

Table and Board use the same authorized page. Switching keeps the applied search,
filters, sort, page, trash state and open preview. Board groups companies by
account owner and people by active company. Each group uses its record or owner
ID, so equal labels stay separate. Groups follow first appearance and cards
retain page order within each group. Ungrouped comes last, even when empty.
It includes people without an active company and companies without an owner.
A denied label lookup pauses the list. People offers Board only with company
access. Counts cover this page alone. No additional query counts or fetches
other groups. Cards use the table’s preview links and trash controls.
The [signed-in board tests](../test/crm_web/live/directory_board_test.exs)
compare membership across pages and exercise access loss and repair.

### Directory calendars

Calendar uses the same page, filters, preview and trash actions as Table.
**Added** and **Changed** group records by UTC day. Previous and Next move one
month without changing the page. A narrow panel shows an agenda of occupied days.
Other months lists the remaining dated records, and Undated keeps records with a
missing timestamp. Counts describe only this page. Records on a day keep page order.

People already includes both dates. For Companies, only Changed needs an extra
read. [DirectoryCalendar](../lib/crm_web/directory_calendar.ex) checks the current
session and reads each visible company by ID, at most 25 per page load. It keeps
only the UTC day from the detail lookup. A refusal, missing record, mismatched
ID or trash state, or invalid timestamp clears the calendar and preview. Retry
checks access again. The [calendar tests](../test/crm_web/live/directory_calendar_test.exs)
cover these checks, UTC boundaries, paging and private views.

## Private directory views

[DirectoryViews](../lib/crm/directory_views.ex) stores one encrypted collection for
each member and directory. A view is a display preference like a favorite. It
creates no business event and confers no access. The member ID, directory and
revision identify the collection. Its names, selected ID and versioned definitions
are sealed together under the owner's workspace member key. The authenticated
context includes the directory and revision. The revision changes on each write,
including selection changes. Two tabs cannot overwrite one another's changes.

The engine's append lock serializes the revision check and key installation with
erasure. Deletion rewrites the collection without that view. Owner erasure destroys
the key and prevents new saves. Erasing someone else cannot remove free text typed
by the owner. The [save form](../lib/crm_web/components/directory_components.ex)
warns about this before submission. No reference labels, rows, contact evidence,
credentials, grants, previews, row selections or search terms belong to a definition.

[SavedDirectory](../lib/crm_web/saved_directory.ex) restores the selected
private view at page one on a fresh visit.
Save captures applied rules, columns, layout, company selection, trash and
sort. Table definitions keep version 1. Version 2 adds the board grouping field.
Version 3 stores the calendar date field. The month lives only in the temporary
link. A fresh calendar opens on the current UTC month. If the grouping or date
field becomes unavailable, confirmed repair switches to Table.
A restore validates the full tree and runs current authorized queries for
records and company labels. A missing company pauses the list until recovery.
Unavailable fields pause it for repair. Confirmation removes affected rules and
empty groups, hides unavailable columns and resets an unavailable sort. Cancel
leaves the definition intact. Reset deselects the view. A stale tab must reload.

An unreadable collection pauses the list before showing records. **Use default
list temporarily** starts a fresh query under current grants and warns that more
records may appear. This choice lasts only in the current LiveView for that
collection revision. Saved view actions stay off and the encrypted collection
remains intact. **Retry saved views** reads it again and restores the selected
view if available. A missing key, erasure, lost access or a storage failure
does not offer this fallback.

### Temporary links

[DirectorySnapshots](../lib/crm_web/directory_snapshots.ex) keeps encrypted, immutable
controls in memory for up to 30 minutes. Each session keeps at most 128 references
per directory so one busy list cannot consume the entire 2,048-entry store.
The oldest reference expires first at either limit. Oversized searches and company
lookups show a field error and preserve the last applied results until corrected.
Only an opaque reference travels in navigation, including Settings return links.
The binding covers the signed-in member, browser session, directory and format
version. Snapshots contain no credentials, grants or result rows. A restart,
another node, eviction, an invalid or repeated parameter, or an old link containing
literal search terms requires recovery. Retry cannot renew a lost reference.
Explicitly reopening a saved view starts a new query under current permissions.
A changed collection invalidates snapshots derived from its earlier revision.
The [private view browser test](../integration/private_views_browser_test.exs)
covers save, restore, permission loss, cancellation and deletion.
[DirectoryList](../lib/crm_web/live/directory_list.ex) checks the session on
interaction and periodically while connected. The [browser regression](../integration/directory_browser_test.exs)
uses synthetic data and runs alone after building assets with Playwright available
to Node. Set DIRECTORY_SHOTS to a private directory for desktop and phone captures.

## Saved opportunity views

The [opportunity view contract](../lib/crm/contracts/opportunity_views.ex) stores a
private definition until its author explicitly shares it. Use compact JSON with an
optional lowercase UUID in `company_id` before `stages`, for example
`{"stages":["meeting","proposal"]}`. Stage names are unique and sorted alphabetically.
Local search and sorting never affect review membership. Only the author replaces
the filters and sharing together at the expected revision. To stop sharing, save
the next revision as private. EHOS decodes the sharing checkbox as a boolean.
The page supplies the canonical definition, view identity and expected revision.

The picker requires both list and resolve access. Without them, the ordinary
deal table remains usable. If an authorized company filter requires an unavailable
company projection, the API returns 503 and the picker offers a retry.
The availability check and the list query share one snapshot. A rebuild
that starts during the request affects the next read.

Every operation requires its unrestricted grant, both opportunity reads and, for
a company filter, both company reads. Replacement checks the existing and proposed
filters under the append lock. Reuse a submission key only for the same actor
and input. A duplicate receipt identifies the original write. Reload the current
view before using it. A view with an inactive company cannot be used.

On reconnect the open editor restores the draft and encrypted submission key
for the same member and view, including the original expected revision. If the
projection is unavailable, the matching form receives the draft. It keeps one
hidden, authenticated and encrypted field so LiveView can resend the same draft
through further disconnects. The field includes the original editor token and
bounded filter and sharing choices. It cannot be combined with raw edits or
submitted as a command. Retry only reads. Both Retry and a successful reconnect
check the current member, URL target, edit rights and company before restoring
the editor.
Replaying unchanged search or filter controls preserves the draft. After a
lost reply, submit the unchanged draft to confirm the original write.
A confirmed save starts a new edit. If another edit won, refresh and reconcile
before saving. A full reload discards the draft.
A retired stage makes a saved definition unavailable and removes it from the
picker. It never counts as an empty result. Recovery cannot silently drop a
retired stage from a draft.

The list counts visible, usable definitions before paging (1–100 per page).
Resolve reads one consistent snapshot, including all current matching active IDs,
the definition, revision and UTC time. A dated empty set is a valid result.
A refusal or absent snapshot cannot establish a gap. Review consumers must keep
their own authorized evidence if they need to explain earlier membership.
The in-transaction projection keeps only the current definition, sealed under the
author's key. Rebuild it in event order after the additive migration. Erasure
removes the author's rows and replay skips erased definitions.

## Workspace directory views

In Companies and People, **Workspace views** opens the current catalogue. A generated
name encodes the entire publication ID with its random half first. Every action
identifies the same name and revision. Local changes to columns, sorting, filters,
search or record scope keep the original revision checks. An unchanged shared view
offers neither publication nor update.

Publishing shares ordered fields, sort and direction, and optionally a
tree of missing-field tests. Apply pending filters first. Search, trash, a company
selection or a literal anywhere in the tree prevents publication. The current
layout, grouping, calendar month and selected private view stay personal.

Opening uses the viewer’s page, list and find grants and the same directory loading
path as a private view. People definitions that reference companies also require all
three company grants. A temporary link checks the shared revision before and after
loading, including an empty page. The connected page checks on interaction and every
30 seconds. Access changes take effect when the session presents updated grants.
A failed check clears results and previews. Retry checks the original revision.
Open the latest revision explicitly from Workspace views after an edit.

An author can replace an unreadable definition from a working directory page, or
withdraw it. These controls use the author’s own mutation targets and never reveal
unreadable fields. Confirmation shows the exact authorized definition and any
proposed replacement. A hidden definition stays unavailable. Replacing it can widen
the result. Recovery and confirmation check the original author, grant and revision.
A stale submission requires a new selection. An empty form on mount lets LiveView
match the pending form before the workspace menu reopens. A reconnect
can recover the encrypted confirmation for 30 minutes. It binds the subject,
directory, original input and command key. A duplicate receipt must match the
submission and the current authorized revision before the page opens it.

The [browser test](../integration/workspace_views_browser_test.exs) uses the same
asset and Playwright setup as private views. DIRECTORY_SHOTS selects the private
output folder for synthetic desktop and narrow-screen evidence.

## Company account fields

The [account forms](../lib/crm_web/account_context.ex) require the company and account
context reads. Each mutation requires its own unrestricted grant, including clearing a
rating. Each encrypted submission binds the member, company, action, original revision
and retry key. Reconnection restores drafts without submitting them. Reload discards
only that field's draft. Setting and clearing a rating share a revision. The
[retention warning](operations.md#company-account-context) precedes brief and tag entry.
Run [the browser check](../integration/account_context_browser_test.exs) with built assets,
Playwright and Chromium. Set `DIRECTORY_SHOTS` to a private directory for synthetic captures.

## Field settings

Settings opens the [field editor](../lib/crm_web/live/custom_fields_panel.ex)
directly for a field administrator without mailbox access. The editor uses the
signed-in Settings page with `section=fields`. That section skips mailbox queries.
Select the record kind, then an active or archived definition. Older versions are
read-only. An administrator needs independent [read grants](#custom-field-definitions)
to browse and confirm a saved version. The editor checks the session on each interaction
and periodically clears access after revocation. A retry must match the submitted
identity, version and content. Refresh before editing after an uncertain result.

Workspace views offer active fields for the directory. Selecting a field affects only
the proposed shared definition. Selected fields outside the current page stay visible
and removable without taking a place on that page. An unavailable selection hides its
name and blocks publication until removed. Confirmation and recovery resolve current
names for both definitions. A name change after review requires fresh confirmation.
Opening a publication resolves the current name again.
[Record values](#record-values) appear only in authorized shared cells. Saving a private view never
copies these columns. The [live tests](../test/crm_web/live/custom_fields_test.exs)
exercise both directories and the signed-in lifecycle.

## Custom field definitions

[The contract](../lib/crm/contracts/custom_fields.ex) treats definitions as immutable
business configuration. Names, help text and choice labels survive archival in unsealed
history. Never put personal data, record values or secrets in them. Existing records
have no inferred definition or value. Every successful command appends a complete
snapshot. A stale expected version cannot overwrite a revision.

Within one record kind, the key is permanent and cannot shadow a system field.
Current names, including archived names, are reserved after Unicode normalization,
case folding and whitespace collapse. The UUID, kind, key and type stay fixed.
[Constraint validation](../lib/crm/custom_fields/rules.ex) accepts a JSON object
without duplicate or unknown keys. Text accepts an optional positive max_length
up to 100000. Number and date accept optional inclusive min and max bounds, with
calendar dates in ISO format. Money also requires a three-letter uppercase currency.
Boolean takes an empty object. Single choice requires at least two unique ID and
label pairs. A revision can widen a range or add options. It must preserve existing
option IDs and the currency. A different meaning needs a new field.

A catalogue page uses the last returned field UUID as its exclusive cursor, starting
with `start`, and returns at most 100 definitions. The requested query and unrestricted
list and find grants for the kind are independent of administration. Historical access
uses today's grants. See [field settings](#field-settings) and
[shared dependencies](operations.md#shared-field-dependencies).

## Record values

On an active company, person or opportunity, **Custom fields** lists ten definitions
at a time. This catalogue needs explicit list access to definitions. Direct reads
of a known field need its lookup grant, unrestricted list and find on the record
kind, and current value access. Each write also needs the record edit grant and its
own set or clear grant. Delegated actors cannot use these actions. History has a
separate grant and includes archived fields. The panel checks the session on
submission and periodically while open. After a conflict, review the refreshed
record before submitting a new change. The API accepts a retry key only for the
same submitted fields and JSON string under current grants.

A current read accepts one active field and one to 100 distinct comma-separated
record UUIDs. A missing row means unavailable. Never entered has revision zero.
Cleared has a positive revision and no value. False and zero are set. The current
field version can differ from the version at the last change. History starts at
`start`, then uses the last revision as an exclusive cursor, newest first. Each
change records its original definition version. Values alone do not prevent archive.

[Typed input](../lib/crm/custom_values/value.ex) is a JSON string containing only
`type` and `value`. Numbers and bounds are exact JSON numbers. Money uses integer
`amount_micros` and the definition's `currency_code`. The editor and bounds use
currency units, so EUR 1.000001 stores 1000001 micros. No rounding is allowed.
Use a choice ID, a real ISO calendar date, a JSON boolean or nonblank text for
the other types. Respect the field limits. Keep secrets, private correspondence
and personal details about others out of these fields. Erasing a person cannot
remove copies on other records. See [retention and recovery](custom-values.md#record-value-recovery).

The [shared table](../lib/crm_web/record_values.ex) reads only the displayed IDs
under current directory, relationship and shared view permissions. Each field is
independent of metrics, including when their UUIDs coincide. Private preferences,
searches, filters, sorts, workflows and the timeline never receive these values.

## Organization metrics

[Business metrics](../lib/crm_web/live/metrics_panel.ex) opens with `section=metrics` under **Settings → Data model**.
It requires an explicit administration action, both metric reads and unrestricted
list and find for the selected record kind. Each button requires its own grant.
The dependency read is separate. A missing grant hides the control. After a
session change, reopen Settings with current grants and inspect the revision
before repeating an uncertain submission. Names, abbreviations and meanings
are permanent business configuration. Never include people, secrets or evidence
about a customer.

[Metric policy](../lib/crm/contracts/organization_metrics.ex) separates the
latest draft from the active version, effective date and switch. Each accepted
change advances revision. A first activation leaves the switch off. A successor
preserves the switch. Restore copies an archived definition to a new draft.
Manual activation remains independent of formula review. Settings evaluates
synthetic examples only. The installation can configure either, both or neither of the company
money keys `abv` and `arr`. Customer annual revenue remains independent.

The public catalogue pages enabled active definitions by stable ID, up to 100
per page. For readers restricted to one record kind, `crm.find_metric` returns the
same 403 for missing or malformed IDs, other kinds and any metric or version
they cannot see. Readers of both kinds get a null row for absent or hidden
metrics. A versioned Settings lookup checks current metric and record grants
even for archived versions. Only the explicit grants scope is supported.
Shared Companies columns use the active label and require current view,
directory and metric lookup grants. A bound ABV column can show a live
amount. Eligible formulas run on demand through the separately authorized
[calculation panel](custom-values.md#checking-a-result-in-a-directory).
A column without a supported cell value shows Unavailable. Their sealed definition holds only `metric:<uuid>`. This namespace
is distinct from custom fields even for identical UUIDs. No metric becomes a
private preference, sort key, filter or stored result. Reconnect and confirmation
check the reviewed labels and active versions again.

Under the append lock, [reference checks](../lib/crm/workspace_views.ex)
reconcile current publications with their streams, erasures and sealed revisions.
A reference blocks removal of table support. A lagging, incomplete or unreadable
source blocks activation and re-enablement even for a compatible definition.
Both appear as blocked without disclosing publication details. Disable always
remains possible. Revalidation pauses affected views and clears results.
A disabled metric keeps its references. An authorized author can replace or
withdraw a publication. Losing edit access leaves it blocked until rights return
or erasure releases it. Metric administration grants no override. See the
[API lifecycle tests](../test/crm_web/organization_metrics_test.exs) and
[mixed column tests](../test/crm_web/live/metrics_test.exs).

### Review and recover a formula

Create a formula definition and open its draft. In **Rule and field bindings**,
choose an operation and give each input a fixed value, a permitted field with its
unit and version, or a yearly benchmark. A different operation replaces its inputs.
Field choices require field list, lookup and current value access. Enter money as
`20000` or `20,000.50`. The editor converts up to six decimal places exactly.
Leave a missing input blank and enter `unknown` as its expectation.

**Try an example** calculates one synthetic case. **Add as test case** copies
the inputs and result into the editable suite. Check the expectation independently
before choosing **Run tests**. Each edit clears the review. Preview uses the
same [compiler](../lib/crm/metrics/formula.ex) as the internal evaluator without
creating a record, calling a provider or storing an answer. Saving freezes the
reviewed bytes for that definition version, including failed examples. History
can persist indefinitely. Use only synthetic quantities and
business configuration. Exclude customer identifiers and real observations.

[Packages](../lib/crm/metrics/package.ex) pin format v1, evaluator 1, a positive
expression version, the expression string and output unit. The envelope is
bounded to 128 KiB. Bind a name such as `months` to a numeric field using
`{"field_id":"<field UUID>","version":1,"unit":"month"}`. Each of 1–20 cases
has an ISO date, exactly the named inputs and an expected quantity or
`"unknown"`. Use null for a missing input and `"0"` for known zero. All cases
are mandatory. At least one must return a known correct result.

A yearly parameter such as `days` has its own immutable identity within the
metric. For example, use
`{"source":"calendar","year":2026,"version":1,"unit":"day","value":"227","from":"2026-01-01","through":"2026-12-31"}`.
Reference the source once by name or by one legacy row key. Each source uses a
single unit and one row per year. The contract start date selects the row for
the entire term, including months after December. Both bounds are inclusive.
Missing years, ambiguous references and dates outside the period fail review.
Increase the version before changing a saved value or validity period. A restored definition opens a new draft with the accessible source
package for review. Review and save again before confirming its digest and date.

For an ABV rehearsal use the company money key `abv`. EUR 20,000/month starting
in December for three actual months yields EUR 60,000. Indefinite TA and a
15-month term each count 12 months and yield EUR 240,000. **Load day-rate
example** replaces unsaved edits with EUR 850/day times yearly working days,
divided by 12 and multiplied by the applicable months. Three months starting
on 31 December 2026 use 227 days and yield EUR 48,237.50. Starting on
1 January 2027 uses 228 days and yields EUR 48,450. The `arr` rehearsal
proposes monthly recurring revenue times 12. Both templates accept synthetic
bindings and retain mandatory cases. Neither can activate for live use. Existing
manual keys cannot change mode. No standalone value store is implied.

The [review boundary](../lib/crm/metrics/review.ex) requires direct unrestricted
grants for the action, both metric reads, and record list and find. Each field,
even in an unselected branch, also requires field lookup and current value
access. A saved preview requires package lookup. Editing and unsaved preview
require save. Reopen after restoring grants. A stale source needs a successor
draft with a current binding. Refresh, compare the active and proposed versions, then confirm the
revision and effective date. Settings binds confirmation to the saved digest.
The dependency status appears only with permission to query it. Failures preserve the prior policy.

[History](../lib/crm/metrics/timeline.ex) combines definition and formula
revisions, dependencies and stream evidence in one database statement per
batch. Settings reads the selected kind in key order and stops after the page.
A single lookup uses the indexed metric stream. Field retirement still checks
all histories because a missing dependency projection cannot establish safety. The latest
activation reserves its complete field set even while disabled. Disable
immediately if a source changes. To retire a field, activate a reviewed
successor without that field. Drafts alone reserve nothing. When projections
disagree, rebuild from the event log before retrying. Never patch a row.
The [policy tests](../test/crm_web/formula_policy_test.exs) cover both archive
orderings, replacement and replay. Record lifecycle revision zero corresponds
to evaluator generation one, with each transition advancing the generation.

### Optional formula suggestions

In a current unsaved money formula, combine a goal and coverage period
from the permitted phrases. Optionally approve fields for the rate and contract months. Annual rules use a fixed year.
ABV and ARR use synthetic inputs only. Preview shows the exact JSON body.
Only fixed phrases and typed aliases enter the prompt. Field names and IDs,
manual edits, values, records, history and existing examples stay local.

Confirm once to request a suggestion. Cancel or edit the manual draft to discard it. A request
already sent may finish. After 15 seconds the editor ignores late results.
A changed session, source or revision invalidates the suggestion. Retry with
a new preview. The [proposal](../lib/crm/metrics/proposal.ex) accepts one
model-authored expression of three to nine postfix tokens, synthetic inputs
and a question from a fixed list. The local compiler checks the units and exact
set of approved aliases. For custom rules the manual editor and previous results stay
out of view while the proposal is open. Enter an independent expected amount
and choose **Check total**. Blank or invalid answers reveal no calculated total.
A disagreement shows the submitted amount and the local result for the current
inputs and constants. Correct either side and check again without another request.
Cancel restores the unchanged draft. A match unlocks **Copy to draft**.

ABV and ARR must pass the mandatory template cases, which replace the suggested
example on copy. Each local check and copy verifies access, sources and revision.
Copy repeats the manual review, replaces unsaved edits and clears prior trials
and tests. Run tests again before saving. Activation
and enablement retain their own controls. See [provisioning](../ARCHITECTURE.md#optional-formula-drafting)
for rollout and the controlled browser test.

### Internal formula checks

[Formula](../lib/crm/metrics/formula.ex) accepts the same JSON for human and
assisted drafts. Its caller supplies a pinned calculation, fresh evidence and
a current verified credential at each use. These are trusted internal inputs.
Never accept a snapshot or actor from a request, reuse an earlier permission
decision or serve a cached result. The evaluator cannot discover a revocation
from stale evidence. It has no endpoint, live reads, writes or activation path.

Pin the exact expression bytes and revision, evaluator version, metric ID,
version, revision, explicit grants scope and unit, record identity, kind,
lifecycle and explicit ISO date. The input map names only terminal fields
and parameters. Each field belongs to that record and pins its definition,
lifecycle, value revision and state. A parameter key identifies one immutable
version with a source, year, unit and inclusive period. Supply each version
under a distinct key so a newer benchmark cannot replace an older one.
At EUR 500/day, 20 days/month and three months, the pinned result stays
EUR 30,000 even if the next benchmark uses 22 days.

The v1 envelope has `format` equal to `"v1"` and one `root`. A node contains
`unit` and `value`, a single `ref` key, or `op` and ordered `args`.
Only terminal references are allowed, so a formula cannot call itself or
another formula. Duplicate keys, extra keys and unused inputs are refused.
The root counts toward depth 16 and the 128 nodes. At most 16 KiB and 32
distinct inputs are admitted. Each node reserves one type check and one
execution step within the 256-step budget, including both arms of `if`.

[Quantities](../lib/crm/metrics/formula/quantity.ex) use decimal strings
with at most 38 digits and 12 decimal places, JSON booleans and signed
64-bit integer strings for money in millionths. A 15% factor is the ratio
`"0.15"`. Products and quotients must resolve to a supported dimension.
Use a single currency throughout. Conversion and rounding belong outside
this boundary. Reduced fractions retain at most 38 digits per component.
EUR 20,000 divided by three cannot be returned as exact millionths.

A missing grant, stale version, disabled or erased input makes the entire
answer unavailable, including inputs in unselected branches. Reauthorize
and rebuild evidence before retrying. After validation, only the selected
branch runs. An independent calculation error such as division by zero
takes precedence over an unknown value. Never entered and cleared values
give unknown when needed. Confirmed zero remains zero. Refusals include no
amount, source identity or breakdown. The [examples](../test/crm/metrics/formula_test.exs)
exercise these rules against signed synthetic credentials.

## Accepted orders

On the destination company, use **Accepted orders** to look up the permanent
register number. Choose the linked opportunity and enter the actual confirmation
date. Add a row for each project or full-time position. Give each a stable,
unique line ID, start date, rate, currency and duration. Projects use monthly
rates and fixed months. Positions also allow daily rates or indefinite duration.
Use spaces for thousands and a comma or point for up to six decimal places.
Four months at EUR `20 000,50` yield EUR `80 002`. With one to three digits
before a separator and exactly three after it, the rate could mean two things.
For twenty thousand enter `20 000` or `20000`. For one and a half enter `1.50`
or `1.5000`. Add a trailing zero to keep an exact fraction such as `1.2340`.
Review the normalized amounts and annual plan revisions. Back preserves the
draft, and each invalid field shows its own error. Check every line before
attesting. Corrections replace every line and can transfer the order. Withdrawal
is final. After a refusal or a change to the order, choose **Refresh order and
keep draft**. Compare the latest revision and attribution with your draft,
reconcile any intervening corrections, then review and confirm again. Refresh
alone saves nothing. Drafts live only in the open panel and clear on loss of
access or removal of the source.

In **Settings → Data model → Business metrics**, look up the start year before saving
approved annual billable days. Source codes use `plan-YYYY` with an optional
hyphen and one to eight revision digits. Keep names and free text out. There
are no default days. To display the result, explicitly activate and enable a
manual company money metric with key `abv` and the desired surfaces. Select
its column in a shared company table. A formula reservation blocks manual
display. Never convert that reservation or activate a rehearsal. See
[reporting and recovery](reporting.md#accepted-orders-and-annualized-booking-value).
