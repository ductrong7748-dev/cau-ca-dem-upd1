-- CÂU CÁ ĐÊM
-- Chạy bằng SQL Editor của project Supabase.
-- Giữ tài khoản và điểm hiện có nếu bảng players đã tồn tại.

create table if not exists public.players (
  id uuid primary key references auth.users(id) on delete cascade,
  name text not null default 'Ngư thủ',
  coins integer not null default 0,
  score integer not null default 0,
  caught integer not null default 0,
  rod integer not null default 1,
  location integer not null default 0,
  inventory jsonb not null default '[]'::jsonb,
  quest_date text not null default '',
  quest_count integer not null default 0,
  quest_claimed boolean not null default false,
  updated_at timestamptz not null default now()
);

create table if not exists public.fishing_sessions (
  user_id uuid primary key references auth.users(id) on delete cascade,
  phase text not null default 'idle',
  started_at timestamptz,
  bite_at timestamptz,
  hooked_at timestamptz,
  last_reel_at timestamptz,
  progress integer not null default 0,
  fish_index integer not null default 0
);

alter table public.players enable row level security;
alter table public.fishing_sessions enable row level security;

-- Thu hồi quyền truy cập bảng trực tiếp của phiên bản game cũ.
revoke all on table public.players from public, anon, authenticated;
revoke all on table public.fishing_sessions from public, anon, authenticated;

grant usage on schema public to authenticated;

-- Hàm nội bộ: lấy hồ sơ, tạo nếu chưa có và cập nhật nhiệm vụ ngày.
create or replace function public._fishing_player()
returns public.players
language plpgsql
security definer
set search_path = ''
as $$
declare
  uid uuid := (select auth.uid());
  p public.players;
  player_name text;
  current_day text := (now() at time zone 'Asia/Ho_Chi_Minh')::date::text;
begin
  if uid is null then
    raise exception 'Bạn cần đăng nhập.';
  end if;

  select left(
    coalesce(nullif(btrim(raw_user_meta_data->>'display_name'), ''), 'Ngư thủ'),
    25
  )
  into player_name
  from auth.users
  where id = uid;

  insert into public.players (id, name)
  values (uid, coalesce(player_name, 'Ngư thủ'))
  on conflict (id) do nothing;

  select * into p
  from public.players
  where id = uid
  for update;

  if p.quest_date is distinct from current_day then
    update public.players
    set quest_date = current_day,
        quest_count = 0,
        quest_claimed = false,
        updated_at = now()
    where id = uid
    returning * into p;
  end if;

  return p;
end;
$$;

-- Hàm nội bộ: chỉ trả dữ liệu của chính người chơi.
create or replace function public._fishing_state()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  p public.players;
  s public.fishing_sessions;
begin
  p := public._fishing_player();

  select * into s
  from public.fishing_sessions
  where user_id = p.id;

  return jsonb_build_object(
    'name', p.name,
    'coins', p.coins,
    'score', p.score,
    'caught', p.caught,
    'rod', p.rod,
    'location', p.location,
    'inventory', p.inventory,
    'quest_count', p.quest_count,
    'quest_claimed', p.quest_claimed,
    'phase', coalesce(s.phase, 'idle'),
    'bite_at', s.bite_at,
    'progress', coalesce(s.progress, 0)
  );
end;
$$;

-- Mọi thao tác thay đổi game đều đi qua hàm này.
create or replace function public.fishing_action(
  p_action text,
  p_value integer default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  p public.players;
  s public.fishing_sessions;
  t timestamptz := clock_timestamp();
  next_bite timestamptz;
  reaction_seconds numeric;
  elapsed_ms numeric;
  new_progress integer;
  fish_no integer;
  fish_names text[] := array[
    'Cá rô', 'Cá chép', 'Cá trê', 'Cá lóc', 'Lươn bạc', 'Cá vàng đêm',
    'Cá trắm', 'Cá hồi sương', 'Cá tầm', 'Cá chình', 'Cá mặt trăng', 'Cá ma',
    'Cá thu', 'Cá ngừ', 'Cá kiếm', 'Cá mập con', 'Cá rồng biển', 'Thủy quái đêm'
  ];
  fish_values integer[] := array[
    8, 15, 20, 28, 38, 80,
    26, 45, 65, 85, 125, 240,
    55, 85, 130, 190, 320, 750
  ];
  fish_points integer[] := array[
    10, 18, 25, 35, 48, 100,
    35, 55, 80, 110, 160, 300,
    70, 110, 170, 250, 420, 1000
  ];
  roll double precision;
  earned integer;
  cost integer;
  result_message text := '';
begin
  p := public._fishing_player();

  select * into s
  from public.fishing_sessions
  where user_id = p.id
  for update;

  if p_action = 'profile' then
    return public._fishing_state();

  elsif p_action = 'cast' then
    if s.phase = 'waiting'
       and t <= s.bite_at
         + (2.2 + least(p.rod, 10) * 0.3) * interval '1 second' then
      raise exception 'Lượt câu trước chưa kết thúc.';
    end if;

    if s.phase = 'fight'
       and t < s.hooked_at + interval '15 seconds' then
      raise exception 'Hãy kéo xong lượt câu trước.';
    end if;

    next_bite := t + (2 + random() * 3) * interval '1 second';

    insert into public.fishing_sessions (
      user_id, phase, started_at, bite_at,
      hooked_at, last_reel_at, progress, fish_index
    )
    values (
      p.id, 'waiting', t, next_bite,
      null, null, 0, 0
    )
    on conflict (user_id) do update
    set phase = 'waiting',
        started_at = excluded.started_at,
        bite_at = excluded.bite_at,
        hooked_at = null,
        last_reel_at = null,
        progress = 0,
        fish_index = 0;

    return jsonb_build_object(
      'status', 'waiting',
      'bite_at', next_bite,
      'message', 'Đã thả câu. Hãy nhìn phao!'
    );

  elsif p_action = 'hook' then
    if s.phase is distinct from 'waiting' then
      raise exception 'Bạn chưa thả câu.';
    end if;

    reaction_seconds := 2.2 + least(p.rod, 10) * 0.3;

    if t < s.bite_at then
      raise exception 'Cá chưa cắn câu.';
    end if;

    if t > s.bite_at + reaction_seconds * interval '1 second' then
      update public.fishing_sessions
      set phase = 'idle'
      where user_id = p.id;

      return jsonb_build_object(
        'status', 'escaped',
        'message', 'Cá đã chạy mất. Thả câu lại nhé!'
      );
    end if;

    roll := random() * 100;

    fish_no := (
      case
        when roll < 43 then 1
        when roll < 70 then 2
        when roll < 86 then 3
        when roll < 95 then 4
        when roll < 99 then 5
        else 6
      end
    ) + least(greatest(p.location, 0), 2) * 6;

    update public.fishing_sessions
    set phase = 'fight',
        hooked_at = t,
        last_reel_at = null,
        progress = 0,
        fish_index = fish_no
    where user_id = p.id;

    return jsonb_build_object(
      'status', 'fight',
      'message', 'Cá mắc câu! Kéo dây đều tay.'
    );

  elsif p_action = 'reel' then
    if s.phase is distinct from 'fight' then
      raise exception 'Chưa có cá để kéo.';
    end if;

    if t > s.hooked_at + interval '15 seconds' then
      update public.fishing_sessions
      set phase = 'idle'
      where user_id = p.id;

      return jsonb_build_object(
        'status', 'escaped',
        'message', 'Cá đã vùng thoát!'
      );
    end if;

    -- Một lần kéo hợp lệ cách lần trước ít nhất 300 ms.
    -- Auto-click nhanh hơn không giúp tăng tiến độ.
    if s.last_reel_at is not null
       and t < s.last_reel_at + interval '300 milliseconds' then
      return jsonb_build_object(
        'status', 'too_fast',
        'progress', s.progress,
        'message', 'Kéo đều tay, đừng bấm quá nhanh!'
      );
    end if;

    elapsed_ms := extract(epoch from
      (t - coalesce(s.last_reel_at, s.hooked_at))) * 1000;

    new_progress :=
      greatest(0, s.progress - floor(elapsed_ms / 450)::integer * 2)
      + 15 + least(p.rod, 10) * 2;

    if new_progress < 100 then
      update public.fishing_sessions
      set progress = new_progress,
          last_reel_at = t
      where user_id = p.id;

      return jsonb_build_object(
        'status', 'fight',
        'progress', new_progress,
        'message', 'Cá đang vùng vẫy! Tiếp tục kéo.'
      );
    end if;

    -- Không thể hoàn tất một lượt kéo trong thời gian phi thực tế.
    if t < s.hooked_at + interval '1.8 seconds' then
      update public.fishing_sessions
      set progress = 95,
          last_reel_at = t
      where user_id = p.id;

      return jsonb_build_object(
        'status', 'fight',
        'progress', 95,
        'message', 'Giữ chắc cần, cá vẫn đang vùng vẫy!'
      );
    end if;

    if jsonb_array_length(p.inventory) >= 8 then
      update public.fishing_sessions
      set phase = 'idle'
      where user_id = p.id;

      return jsonb_build_object(
        'status', 'bag_full',
        'message', 'Thùng đã đầy. Hãy bán cá trước khi câu tiếp.'
      );
    end if;

    fish_no := s.fish_index;

    if fish_no < 1 or fish_no > 18 then
      raise exception 'Lượt câu không hợp lệ.';
    end if;

    update public.players
    set inventory = p.inventory || jsonb_build_array(
          jsonb_build_object(
            'name', fish_names[fish_no],
            'value', fish_values[fish_no]
          )
        ),
        score = score + fish_points[fish_no],
        caught = caught + 1,
        quest_count = quest_count + 1,
        updated_at = now()
    where id = p.id;

    update public.fishing_sessions
    set phase = 'idle',
        progress = 0
    where user_id = p.id;

    return jsonb_build_object(
      'status', 'caught',
      'fish', fish_names[fish_no],
      'points', fish_points[fish_no],
      'message', 'Bắt được ' || fish_names[fish_no]
        || '! +' || fish_points[fish_no] || ' điểm BXH.'
    );

  elsif p_action = 'sell' then
    select coalesce(sum((item->>'value')::integer), 0)
    into earned
    from jsonb_array_elements(p.inventory) as item;

    if earned <= 0 then
      raise exception 'Thùng cá đang trống.';
    end if;

    update public.players
    set coins = coins + earned,
        inventory = '[]'::jsonb,
        updated_at = now()
    where id = p.id;

    result_message := 'Đã bán cá, nhận ' || earned || ' xu.';

  elsif p_action = 'upgrade' then
    if p.rod >= 10 then
      raise exception 'Cần câu đã đạt cấp tối đa.';
    end if;

    cost := p.rod * 75;

    if p.coins < cost then
      raise exception 'Bạn chưa đủ xu để nâng cấp.';
    end if;

    update public.players
    set coins = coins - cost,
        rod = rod + 1,
        updated_at = now()
    where id = p.id;

    result_message := 'Nâng cấp cần câu thành công!';

  elsif p_action = 'claim' then
    if p.quest_count < 5 or p.quest_claimed then
      raise exception 'Chưa thể nhận thưởng nhiệm vụ.';
    end if;

    update public.players
    set coins = coins + 100,
        quest_claimed = true,
        updated_at = now()
    where id = p.id;

    result_message := 'Hoàn thành nhiệm vụ! +100 xu.';

  elsif p_action = 'location' then
    if p_value is null or p_value not between 0 and 2 then
      raise exception 'Vùng câu không hợp lệ.';
    end if;

    if p.score <
      case p_value when 0 then 0 when 1 then 300 else 900 end then
      raise exception 'Bạn chưa đủ điểm mở vùng này.';
    end if;

    if s.phase in ('waiting', 'fight') then
      raise exception 'Hãy hoàn thành lượt câu trước.';
    end if;

    update public.players
    set location = p_value,
        updated_at = now()
    where id = p.id;

    result_message := 'Đã chuyển vùng câu.';

  else
    raise exception 'Thao tác không hợp lệ.';
  end if;

  return jsonb_build_object(
    'status', 'ok',
    'message', result_message
  );
end;
$$;

-- BXH chỉ công bố tên và thành tích, không công bố email hoặc giỏ cá.
create or replace function public.fishing_leaderboard()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(
    jsonb_agg(
      jsonb_build_object(
        'name', ranked.name,
        'score', ranked.score,
        'caught', ranked.caught
      )
      order by ranked.score desc, ranked.caught desc
    ),
    '[]'::jsonb
  )
  from (
    select name, score, caught
    from public.players
    order by score desc, caught desc
    limit 10
  ) as ranked;
$$;

-- Chỉ người đã đăng nhập được gọi các hàm công khai.
revoke all on function public._fishing_player() from public, anon, authenticated;
revoke all on function public._fishing_state() from public, anon, authenticated;
revoke all on function public.fishing_action(text, integer)
  from public, anon, authenticated;
revoke all on function public.fishing_leaderboard()
  from public, anon, authenticated;

grant execute on function public.fishing_action(text, integer)
to authenticated;
grant execute on function public.fishing_leaderboard()
to authenticated;
