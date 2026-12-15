/* dwgview: DWG 도면을 앱이 그리기 쉬운 단순한 이진 자료(DWV)로 바꾼다.
 *
 * 읽기는 LibreDWG(GPLv3)가 맡는다. 앱(Dart)은 이 파일이 만든 DWV 형식만 알면 되므로,
 * 나중에 다른 DWG 읽기 엔진으로 바꿀 때는 이 파일만 새로 쓰면 된다.
 *
 * DWV 형식 (모두 little-endian)
 *   "DWV1"
 *   u32 레이어 수, 레이어마다: str 이름, u32 색, u8 플래그(1 꺼짐, 2 동결)
 *   u32 블록 수, 블록마다:
 *     str 이름, u8 플래그(1 외부참조, 2 모델 공간), str 외부참조 경로,
 *     f64 기준점 x, y, u32 개체 수, 개체들
 *   개체: u8 종류, i32 레이어 번호(-1 없음), u32 색, 내용
 *     1 선(폴리선): u8 닫힘, u32 점 수, 점(f64 x, y)…
 *     2 채움: u32 고리 수, 고리마다 u32 점 수, 점…   (짝홀 규칙)
 *     3 한 줄 글자: f64 x, y, 맞춤x, 맞춤y, 높이, 회전(라디안), 폭 비율,
 *        u8 가로 맞춤, u8 세로 맞춤, str 글자
 *     4 여러 줄 글자: f64 x, y, 높이, 상자 폭, 회전, 줄 간격 비율, u8 붙임점(1~9), str 글자
 *     5 블록 넣기: i32 블록 번호, f64 x, y, 배율x, 배율y, 회전, u16 열, u16 행, f64 열 간격, 행 간격,
 *        u32 자르기(XCLIP) 점 수, 점(블록 좌표)…  (0이면 자르지 않음)
 *     6 선분 묶음(해치 무늬): u32 선분 수, 선분마다 점 2개
 *     7 원호: f64 중심x, 중심y, 반지름, 시작각, 쓸어간 각(라디안, 반시계 +). 원은 2π
 *     8 볼록 폴리선: u8 닫힘, u32 점 수, 점마다 f64 x, y, 볼록값(bulge)
 *     9 뷰포트(배치 공간): f64 중심x, 중심y, 폭, 높이, 모델 보기 중심x, 중심y, 모델 보기 높이,
 *        비틀림각, u8 켜짐, u16 번호, u32 동결 레이어 수, i32 레이어 번호…
 *   u32 배치 수, 배치마다: str 이름, u16 탭 순서, i32 블록 번호,
 *     f64 한계 최소x, 최소y, 최대x, 최대y, 범위 최소x, 최소y, 최대x, 최대y, 용지 폭, 높이(mm)
 *   색: 0 블록 따름, 1 레이어 따름, 2 전경색(흰/검정), 0xFF000000|RGB 그 밖
 *   str: u32 바이트 수 + UTF-8
 */
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "dwg.h"
#include "bits.h"
#include "geom.h"

/* MTEXT 서식 코드를 지우고 글자만 남긴다. 줄바꿈(\P)은 '\n', \U+XXXX·\M+nXXXX는 그대로 둔다(앱에서 바꿈).
   libredwg의 mtext_plaintext는 중괄호 묶음 { }과 소문자 \f(글꼴) 코드를 남겨서
   "{\f굴림|b0|i0|c129|p50;외벽}" 같은 글자가 그대로 보였다. */
static char *
fdv_mtext_plain (const char *src)
{
  size_t n = strlen (src);
  char *dest = (char *)malloc (n + 1), *d = dest;
  const char *s = src;
  if (!dest)
    return NULL;
  while (*s)
    {
      if (*s == '{' || *s == '}')
        {
          s++;
          continue;
        }
      if (*s != '\\' || !s[1])
        {
          *d++ = *s++;
          continue;
        }
      s++;
      switch (*s)
        {
        case 'P':
        case 'N': /* 줄바꿈, 새 단 */
          *d++ = '\n';
          s++;
          break;
        case '~':
          *d++ = ' ';
          s++;
          break;
        case '\\':
        case '{':
        case '}':
          *d++ = *s++;
          break;
        case 'U':
        case 'M':
          /* \U+XXXX, \M+nXXXX 는 그대로 (앱이 글자로 바꿈) */
          *d++ = '\\';
          *d++ = *s++;
          break;
        case 'L':
        case 'l':
        case 'O':
        case 'o':
        case 'K':
        case 'k':
          s++; /* 밑줄·윗줄·취소선 켜고 끄기 */
          break;
        case 'S':
          /* 분수·위아래 글자: \S1/2; \S1#2; → 1/2, \S2^; (윗첨자만) → ² */
          {
            char top[64], bot[64];
            int nt = 0, nb = 0, sep = 0;
            s++;
            while (*s && *s != ';')
              {
                char ch = *s;
                if (!sep && (ch == '^' || ch == '#' || ch == '/'))
                  sep = ch;
                else
                  {
                    if (ch == '\\' && s[1])
                      ch = *++s;
                    if (!sep && nt < 63)
                      top[nt++] = ch;
                    else if (sep && nb < 63)
                      bot[nb++] = ch;
                  }
                s++;
              }
            if (*s)
              s++;
            top[nt] = 0;
            bot[nb] = 0;
            if (sep == '^' && nb == 0 && (strcmp (top, "2") == 0 || strcmp (top, "3") == 0))
              {
                /* ² (C2 B2), ³ (C2 B3) */
                *d++ = (char)0xC2;
                *d++ = (char)(top[0] == '2' ? 0xB2 : 0xB3);
              }
            else
              {
                memcpy (d, top, nt);
                d += nt;
                if (nt && nb)
                  *d++ = '/';
                memcpy (d, bot, nb);
                d += nb;
              }
          }
          break;
        case 'A':
        case 'C':
        case 'c':
        case 'H':
        case 'h':
        case 'Q':
        case 'q':
        case 'T':
        case 't':
        case 'W':
        case 'w':
        case 'F':
        case 'f':
        case 'p':
          /* 글꼴·높이·색·기울기·자간·폭·문단: ; 까지 건너뜀 */
          while (*s && *s != ';')
            s++;
          if (*s)
            s++;
          break;
        default:
          /* 모르는 코드는 글자만 남긴다 */
          *d++ = *s++;
          break;
        }
    }
  *d = 0;
  return dest;
}

#if defined(_WIN32)
#  define DV_EXPORT __declspec (dllexport)
#else
#  define DV_EXPORT __attribute__ ((visibility ("default")))
#endif

#ifndef M_PI
#  define M_PI 3.14159265358979323846
#endif

/* ---- 늘어나는 바이트 버퍼 ---- */
typedef struct
{
  uint8_t *p;
  size_t n, cap;
  int oom;
} Buf;

static void
buf_need (Buf *b, size_t k)
{
  if (b->oom)
    return;
  if (b->n + k > b->cap)
    {
      size_t c = b->cap ? b->cap : 1 << 16;
      uint8_t *q;
      while (c < b->n + k)
        c *= 2;
      q = (uint8_t *)realloc (b->p, c);
      if (!q)
        {
          b->oom = 1;
          return;
        }
      b->p = q;
      b->cap = c;
    }
}
static void
put (Buf *b, const void *v, size_t k)
{
  buf_need (b, k);
  if (b->oom)
    return;
  memcpy (b->p + b->n, v, k);
  b->n += k;
}
static void put_u8 (Buf *b, uint8_t v) { put (b, &v, 1); }
static void put_u16 (Buf *b, uint16_t v) { put (b, &v, 2); }
static void put_u32 (Buf *b, uint32_t v) { put (b, &v, 4); }
static void put_i32 (Buf *b, int32_t v) { put (b, &v, 4); }
static void
put_f64 (Buf *b, double v)
{
  if (!isfinite (v))
    v = 0.0;
  put (b, &v, 8);
}
static void
put_str (Buf *b, const char *s)
{
  uint32_t k = s ? (uint32_t)strlen (s) : 0;
  put_u32 (b, k);
  if (k)
    put (b, s, k);
}
static void
put_T (Buf *b, BITCODE_T t)
{
  char *u8 = t ? bit_T_to_utf8 (t) : NULL;
  put_str (b, u8);
  if (u8)
    bit_free_T_utf8 (u8, t);
}
static void
patch_u32 (Buf *b, size_t at, uint32_t v)
{
  if (!b->oom)
    memcpy (b->p + at, &v, 4);
}

/* ---- 공통 ---- */
typedef struct
{
  Dwg_Data *dwg;
  int32_t *layer_of; /* 개체 번호 → 레이어 번호 */
  int32_t *block_of; /* 개체 번호 → 블록 번호 */
  Buf b;
  uint32_t count; /* 지금 블록의 개체 수 */
} Ctx;

static uint32_t
color_code (const Dwg_Color *c)
{
  int idx = c->index;
  if (c->method == 0xc2)
    return 0xFF000000u | (c->rgb & 0xFFFFFF);
  if (c->method == 0xc1)
    return 0;
  if (c->method == 0xc0 && idx == 0)
    return 1;
  if (c->method == 0xc3 && (idx <= 0 || idx >= 256))
    idx = c->rgb & 0xff;
  if (idx < 0)
    idx = -idx;
  if (idx == 0)
    return 0;
  if (idx >= 256)
    return 1;
  if (idx == 7)
    return 2;
  {
    const Dwg_RGB_Palette *pal = dwg_rgb_palette ();
    const Dwg_RGB_Palette *r = &pal[idx];
    return 0xFF000000u | ((uint32_t)r->r << 16) | ((uint32_t)r->g << 8) | r->b;
  }
}

static int
begin_entity (Ctx *x, Dwg_Object *obj, uint8_t type)
{
  Dwg_Object_Entity *ent = obj->tio.entity;
  int32_t layer = -1;
  if (ent->invisible)
    return 0;
  if (ent->layer && ent->layer->obj)
    layer = x->layer_of[ent->layer->obj->index];
  put_u8 (&x->b, type);
  put_i32 (&x->b, layer);
  put_u32 (&x->b, color_code (&ent->color));
  x->count++;
  return 1;
}

/* OCS → WCS (2D) */
static void
ocs (double *ox, double *oy, double x, double y, double z, BITCODE_BE ext)
{
  if (ext.x == 0.0 && ext.y == 0.0 && ext.z >= 0.0)
    {
      *ox = x;
      *oy = y;
      return;
    }
  {
    BITCODE_3DPOINT p, w;
    p.x = x;
    p.y = y;
    p.z = isfinite (z) ? z : 0.0;
    transform_OCS (&w, p, ext);
    *ox = w.x;
    *oy = w.y;
  }
}

static int
arc_steps (double sweep)
{
  int n = (int)ceil (fabs (sweep) / (2 * M_PI) * 96.0);
  return n < 4 ? 4 : n > 400 ? 400 : n;
}

/* 원호를 점들로: start 부터 sweep(부호 있음) 만큼. 끝점 포함 */
static void
put_arc_points (Buf *b, uint32_t *cnt, double cx, double cy, double r,
                double a0, double sweep, int skip_first, double elev,
                BITCODE_BE ext)
{
  int n = arc_steps (sweep), i;
  for (i = skip_first ? 1 : 0; i <= n; i++)
    {
      double a = a0 + sweep * i / n, wx, wy;
      ocs (&wx, &wy, cx + r * cos (a), cy + r * sin (a), elev, ext);
      put_f64 (b, wx);
      put_f64 (b, wy);
      (*cnt)++;
    }
}

/* 볼록(bulge) 있는 폴리선 */
static void
put_bulged (Ctx *x, Dwg_Object *obj, const BITCODE_2RD *pts,
            const double *bulges, uint32_t n, int closed, double elev,
            BITCODE_BE ext)
{
  size_t at;
  uint32_t cnt = 0, i, segs;
  if (n < 1)
    return;
  if (bulges && ext.x == 0.0 && ext.y == 0.0 && ext.z >= 0.0)
    {
      for (i = 0; i < n; i++)
        if (bulges[i] != 0.0 && isfinite (bulges[i]))
          break;
      if (i < n)
        {
          if (!begin_entity (x, obj, 8))
            return;
          put_u8 (&x->b, closed ? 1 : 0);
          put_u32 (&x->b, n);
          for (i = 0; i < n; i++)
            {
              put_f64 (&x->b, pts[i].x);
              put_f64 (&x->b, pts[i].y);
              put_f64 (&x->b, isfinite (bulges[i]) ? bulges[i] : 0.0);
            }
          return;
        }
    }
  if (!begin_entity (x, obj, 1))
    return;
  put_u8 (&x->b, closed ? 1 : 0);
  at = x->b.n;
  put_u32 (&x->b, 0);
  segs = closed ? n : n - 1;
  {
    double wx, wy;
    ocs (&wx, &wy, pts[0].x, pts[0].y, elev, ext);
    put_f64 (&x->b, wx);
    put_f64 (&x->b, wy);
    cnt++;
  }
  for (i = 0; i < segs; i++)
    {
      const BITCODE_2RD p1 = pts[i], p2 = pts[(i + 1) % n];
      double bulge = bulges ? bulges[i] : 0.0;
      if (bulge != 0.0 && isfinite (bulge))
        {
          BITCODE_2BD a, c, cen;
          double r, s0, sw;
          a.x = p1.x;
          a.y = p1.y;
          c.x = p2.x;
          c.y = p2.y;
          if (bulge_to_arc (a, c, bulge, &cen, &r, &s0, &sw))
            {
              put_arc_points (&x->b, &cnt, cen.x, cen.y, r, s0, sw, 1, elev,
                              ext);
              continue;
            }
        }
      if (closed && i == n - 1)
        break; /* 닫힘 표시로 처리 */
      {
        double wx, wy;
        ocs (&wx, &wy, p2.x, p2.y, elev, ext);
        put_f64 (&x->b, wx);
        put_f64 (&x->b, wy);
        cnt++;
      }
    }
  patch_u32 (&x->b, at, cnt);
}

static void
put_line (Ctx *x, Dwg_Object *obj, double x1, double y1, double x2, double y2)
{
  if (!begin_entity (x, obj, 1))
    return;
  put_u8 (&x->b, 0);
  put_u32 (&x->b, 2);
  put_f64 (&x->b, x1);
  put_f64 (&x->b, y1);
  put_f64 (&x->b, x2);
  put_f64 (&x->b, y2);
}

static void
put_points3 (Ctx *x, Dwg_Object *obj, const BITCODE_3DPOINT *p, int n,
             int closed)
{
  int i;
  if (n < 2 || !begin_entity (x, obj, 1))
    return;
  put_u8 (&x->b, closed ? 1 : 0);
  put_u32 (&x->b, (uint32_t)n);
  for (i = 0; i < n; i++)
    {
      put_f64 (&x->b, p[i].x);
      put_f64 (&x->b, p[i].y);
    }
}

static void
put_text_common (Ctx *x, double ix, double iy, double ax, double ay, double h,
                 double rot, double wf, int ha, int va, BITCODE_T s)
{
  put_f64 (&x->b, ix);
  put_f64 (&x->b, iy);
  put_f64 (&x->b, ax);
  put_f64 (&x->b, ay);
  put_f64 (&x->b, h);
  put_f64 (&x->b, rot);
  put_f64 (&x->b, wf > 0 ? wf : 1.0);
  put_u8 (&x->b, (uint8_t)ha);
  put_u8 (&x->b, (uint8_t)va);
  put_T (&x->b, s);
}

static void
do_hatch (Ctx *x, Dwg_Object *obj)
{
  Dwg_Entity_HATCH *h = obj->tio.entity->tio.HATCH;
  BITCODE_2BD **rings;
  BITCODE_BL *nums;
  BITCODE_BL nr = 0, i;
  if (!h->num_paths || !h->paths)
    return;
  rings = (BITCODE_2BD **)calloc (h->num_paths, sizeof (*rings));
  nums = (BITCODE_BL *)calloc (h->num_paths, sizeof (*nums));
  if (!rings || !nums)
    goto out;
  for (i = 0; i < h->num_paths; i++)
    {
      BITCODE_2BD *pts = NULL;
      int n = hatch_path_points (&h->paths[i], 1e-3, &pts);
      if (n >= 3)
        {
          int k;
          for (k = 0; k < n; k++)
            ocs (&pts[k].x, &pts[k].y, pts[k].x, pts[k].y, h->elevation,
                 h->extrusion);
          rings[nr] = pts;
          nums[nr] = n;
          nr++;
        }
      else
        free (pts);
    }
  if (!nr)
    goto out;
  if (h->is_solid_fill || h->is_gradient_fill)
    {
      if (!begin_entity (x, obj, 2))
        goto out;
      put_u32 (&x->b, nr);
      for (i = 0; i < nr; i++)
        {
          BITCODE_BL k;
          put_u32 (&x->b, nums[i]);
          for (k = 0; k < nums[i]; k++)
            {
              put_f64 (&x->b, rings[i][k].x);
              put_f64 (&x->b, rings[i][k].y);
            }
        }
    }
  else if (h->num_deflines && h->deflines)
    {
      /* 무늬 선분. OCS 회전이 없는 보통 도면만 (뒤집힌 OCS는 경계만) */
      const BITCODE_BL max = 200000;
      size_t at;
      uint32_t total = 0;
      if (!(h->extrusion.x == 0.0 && h->extrusion.y == 0.0
            && h->extrusion.z >= 0.0))
        goto outline;
      if (!begin_entity (x, obj, 6))
        goto out;
      at = x->b.n;
      put_u32 (&x->b, 0);
      for (i = 0; i < h->num_deflines && total < max; i++)
        {
          BITCODE_2DPOINT *segs = NULL;
          int n = hatch_pattern_segments (&h->deflines[i], rings, nums, nr,
                                          max - total, &segs);
          if (n > 0)
            {
              int k;
              for (k = 0; k < 2 * n; k++)
                {
                  put_f64 (&x->b, segs[k].x);
                  put_f64 (&x->b, segs[k].y);
                }
              total += n;
            }
          free (segs);
        }
      patch_u32 (&x->b, at, total);
    }
  goto out;
outline:
  for (i = 0; i < nr; i++)
    {
      BITCODE_BL k;
      if (!begin_entity (x, obj, 1))
        break;
      put_u8 (&x->b, 1);
      put_u32 (&x->b, nums[i]);
      for (k = 0; k < nums[i]; k++)
        {
          put_f64 (&x->b, rings[i][k].x);
          put_f64 (&x->b, rings[i][k].y);
        }
    }
out:
  if (rings)
    for (i = 0; i < nr; i++)
      free (rings[i]);
  free (rings);
  free (nums);
}

static void do_entity (Ctx *x, Dwg_Object *obj);

static void
do_attribs (Ctx *x, Dwg_Object *obj, BITCODE_BL num_owned, BITCODE_H *attribs,
            BITCODE_H first, BITCODE_H last)
{
  BITCODE_BL i;
  if (attribs)
    {
      for (i = 0; i < num_owned; i++)
        if (attribs[i] && attribs[i]->obj)
          do_entity (x, attribs[i]->obj);
      return;
    }
  if (first && first->obj)
    {
      Dwg_Object *o = first->obj;
      int guard = 0;
      while (o && guard++ < 10000)
        {
          if (o->fixedtype == DWG_TYPE_ATTRIB)
            do_entity (x, o);
          else
            break;
          if (last && last->obj == o)
            break;
          o = dwg_next_object (o);
        }
    }
  (void)obj;
}

/* XCLIP: INSERT 확장 사전 ACAD_FILTER/SPATIAL 의 SPATIAL_FILTER. 블록 좌표의 다각형으로 */
static void
put_clip (Ctx *x, Dwg_Object *obj)
{
  Dwg_Object_Entity *ent = obj->tio.entity;
  BITCODE_H f, s;
  Dwg_Object_SPATIAL_FILTER *sf;
  const double *m;
  int i;
  if (!ent->xdicobjhandle || ent->is_xdic_missing || !ent->xdicobjhandle->obj)
    goto none;
  f = dwg_find_dicthandle (x->dwg, ent->xdicobjhandle, "ACAD_FILTER");
  if (!f || !f->obj || f->obj->fixedtype != DWG_TYPE_DICTIONARY)
    goto none;
  s = dwg_find_dicthandle (x->dwg, f, "SPATIAL");
  if (!s || !s->obj || s->obj->fixedtype != DWG_TYPE_SPATIAL_FILTER)
    goto none;
  sf = s->obj->tio.object->tio.SPATIAL_FILTER;
  if (!sf->display_boundary_on || sf->num_clip_verts < 2 || !sf->clip_verts
      || !sf->inverse_transform)
    goto none;
  m = sf->inverse_transform;
  if (sf->num_clip_verts == 2)
    {
      double x0 = sf->clip_verts[0].x, y0 = sf->clip_verts[0].y;
      double x1 = sf->clip_verts[1].x, y1 = sf->clip_verts[1].y;
      double cx[4] = { x0, x1, x1, x0 }, cy[4] = { y0, y0, y1, y1 };
      put_u32 (&x->b, 4);
      for (i = 0; i < 4; i++)
        {
          put_f64 (&x->b, m[0] * cx[i] + m[1] * cy[i] + m[3]);
          put_f64 (&x->b, m[4] * cx[i] + m[5] * cy[i] + m[7]);
        }
      return;
    }
  put_u32 (&x->b, sf->num_clip_verts);
  for (i = 0; i < sf->num_clip_verts; i++)
    {
      double px = sf->clip_verts[i].x, py = sf->clip_verts[i].y;
      put_f64 (&x->b, m[0] * px + m[1] * py + m[3]);
      put_f64 (&x->b, m[4] * px + m[5] * py + m[7]);
    }
  return;
none:
  put_u32 (&x->b, 0);
}

static void
put_insert (Ctx *x, Dwg_Object *obj, BITCODE_H bh, BITCODE_3DPOINT ins,
            BITCODE_3DPOINT scale, double rot, BITCODE_BE ext, int cols,
            int rows, double csp, double rsp)
{
  int32_t blk;
  double wx, wy, sx = scale.x, sy = scale.y;
  if (!bh || !bh->obj || bh->obj->fixedtype != DWG_TYPE_BLOCK_HEADER)
    return;
  blk = x->block_of[bh->obj->index];
  if (blk < 0)
    return;
  ocs (&wx, &wy, ins.x, ins.y, ins.z, ext);
  if (!(ext.x == 0.0 && ext.y == 0.0 && ext.z >= 0.0)
      && transform_OCS_2d_is_mirrored (ext))
    {
      sx = -sx;
      rot = -rot;
    }
  if (!begin_entity (x, obj, 5))
    return;
  put_i32 (&x->b, blk);
  put_f64 (&x->b, wx);
  put_f64 (&x->b, wy);
  put_f64 (&x->b, isfinite (sx) && sx != 0 ? sx : 1.0);
  put_f64 (&x->b, isfinite (sy) && sy != 0 ? sy : 1.0);
  put_f64 (&x->b, rot);
  put_u16 (&x->b, (uint16_t)(cols > 0 ? cols : 1));
  put_u16 (&x->b, (uint16_t)(rows > 0 ? rows : 1));
  put_f64 (&x->b, csp);
  put_f64 (&x->b, rsp);
  put_clip (x, obj);
}

static void
do_entity (Ctx *x, Dwg_Object *obj)
{
  if (!obj || obj->supertype != DWG_SUPERTYPE_ENTITY || !obj->tio.entity)
    return;
  switch (obj->fixedtype)
    {
    case DWG_TYPE_LINE:
      {
        Dwg_Entity_LINE *e = obj->tio.entity->tio.LINE;
        put_line (x, obj, e->start.x, e->start.y, e->end.x, e->end.y);
      }
      break;
    case DWG_TYPE_CIRCLE:
    case DWG_TYPE_ARC:
      {
        double cx, cy, r, a0, sw;
        BITCODE_BE ext;
        double elev;
        size_t at;
        uint32_t cnt = 0;
        int closed = obj->fixedtype == DWG_TYPE_CIRCLE;
        if (closed)
          {
            Dwg_Entity_CIRCLE *e = obj->tio.entity->tio.CIRCLE;
            cx = e->center.x;
            cy = e->center.y;
            elev = e->center.z;
            r = e->radius;
            ext = e->extrusion;
            a0 = 0;
            sw = 2 * M_PI;
          }
        else
          {
            Dwg_Entity_ARC *e = obj->tio.entity->tio.ARC;
            cx = e->center.x;
            cy = e->center.y;
            elev = e->center.z;
            r = e->radius;
            ext = e->extrusion;
            a0 = e->start_angle;
            sw = fmod (e->end_angle - e->start_angle, 2 * M_PI);
            if (sw <= 0)
              sw += 2 * M_PI;
          }
        if (!isfinite (r) || r <= 0)
          break;
        if (ext.x == 0.0 && ext.y == 0.0 && ext.z >= 0.0)
          {
            if (!begin_entity (x, obj, 7))
              break;
            put_f64 (&x->b, cx);
            put_f64 (&x->b, cy);
            put_f64 (&x->b, r);
            put_f64 (&x->b, a0);
            put_f64 (&x->b, sw);
            break;
          }
        if (!begin_entity (x, obj, 1))
          break;
        put_u8 (&x->b, closed);
        at = x->b.n;
        put_u32 (&x->b, 0);
        put_arc_points (&x->b, &cnt, cx, cy, r, a0, sw, 0, elev, ext);
        patch_u32 (&x->b, at, cnt);
      }
      break;
    case DWG_TYPE_ELLIPSE:
      {
        Dwg_Entity_ELLIPSE *e = obj->tio.entity->tio.ELLIPSE;
        const BITCODE_3BD a = e->sm_axis, nn = e->extrusion;
        double mx = e->axis_ratio * (nn.y * a.z - nn.z * a.y);
        double my = e->axis_ratio * (nn.z * a.x - nn.x * a.z);
        double span = fmod (e->end_angle - e->start_angle, 2 * M_PI);
        int full, n, i;
        if (span <= 1e-12)
          span += 2 * M_PI;
        full = span > 2 * M_PI - 1e-9;
        n = arc_steps (span);
        if (!begin_entity (x, obj, 1))
          break;
        put_u8 (&x->b, full);
        put_u32 (&x->b, (uint32_t)(n + 1));
        for (i = 0; i <= n; i++)
          {
            double u = e->start_angle + span * i / n;
            put_f64 (&x->b, e->center.x + a.x * cos (u) + mx * sin (u));
            put_f64 (&x->b, e->center.y + a.y * cos (u) + my * sin (u));
          }
      }
      break;
    case DWG_TYPE_LWPOLYLINE:
      {
        Dwg_Entity_LWPOLYLINE *e = obj->tio.entity->tio.LWPOLYLINE;
        if (!e->points || !e->num_points)
          break;
        put_bulged (x, obj, e->points,
                    e->num_bulges >= e->num_points ? e->bulges : NULL,
                    e->num_points, (e->flag & 512) != 0, e->elevation,
                    e->extrusion);
      }
      break;
    case DWG_TYPE_POLYLINE_2D:
      {
        Dwg_Entity_POLYLINE_2D *e = obj->tio.entity->tio.POLYLINE_2D;
        BITCODE_BL i, n = 0;
        BITCODE_2RD *pts;
        double *bul;
        if (!e->vertex || !e->num_owned)
          break;
        pts = (BITCODE_2RD *)calloc (e->num_owned, sizeof (*pts));
        bul = (double *)calloc (e->num_owned, sizeof (*bul));
        if (pts && bul)
          {
            for (i = 0; i < e->num_owned; i++)
              {
                Dwg_Object *v = e->vertex[i] ? e->vertex[i]->obj : NULL;
                Dwg_Entity_VERTEX_2D *vt;
                if (!v || v->fixedtype != DWG_TYPE_VERTEX_2D)
                  continue;
                vt = v->tio.entity->tio.VERTEX_2D;
                if (vt->flag & 16) /* 스플라인 틀 점은 건너뜀 */
                  continue;
                pts[n].x = vt->point.x;
                pts[n].y = vt->point.y;
                bul[n] = vt->bulge;
                n++;
              }
            put_bulged (x, obj, pts, bul, n, (e->flag & 1) != 0, e->elevation,
                        e->extrusion);
          }
        free (pts);
        free (bul);
      }
      break;
    case DWG_TYPE_POLYLINE_3D:
      {
        Dwg_Entity_POLYLINE_3D *e = obj->tio.entity->tio.POLYLINE_3D;
        BITCODE_BL i;
        int n = 0;
        BITCODE_3DPOINT *p;
        if (!e->vertex || !e->num_owned)
          break;
        p = (BITCODE_3DPOINT *)calloc (e->num_owned, sizeof (*p));
        if (!p)
          break;
        for (i = 0; i < e->num_owned; i++)
          {
            Dwg_Object *v = e->vertex[i] ? e->vertex[i]->obj : NULL;
            if (!v || v->fixedtype != DWG_TYPE_VERTEX_3D)
              continue;
            p[n++] = v->tio.entity->tio.VERTEX_3D->point;
          }
        put_points3 (x, obj, p, n, (e->flag & 1) != 0);
        free (p);
      }
      break;
    case DWG_TYPE_SPLINE:
      {
        Dwg_Entity_SPLINE *e = obj->tio.entity->tio.SPLINE;
        BITCODE_3DPOINT *p = NULL;
        int n = spline_flatten (e, 1e-3, &p);
        if (n >= 2)
          put_points3 (x, obj, p, n, 0);
        else if (e->num_fit_pts >= 2 && e->fit_pts)
          put_points3 (x, obj, e->fit_pts, e->num_fit_pts, 0);
        free (p);
      }
      break;
    case DWG_TYPE_SOLID:
    case DWG_TYPE_TRACE:
      {
        Dwg_Entity_SOLID *e = obj->tio.entity->tio.SOLID;
        double px[4], py[4];
        int i;
        /* SOLID 꼭짓점 순서는 1,2,4,3 */
        ocs (&px[0], &py[0], e->corner1.x, e->corner1.y, e->elevation, e->extrusion);
        ocs (&px[1], &py[1], e->corner2.x, e->corner2.y, e->elevation, e->extrusion);
        ocs (&px[2], &py[2], e->corner4.x, e->corner4.y, e->elevation, e->extrusion);
        ocs (&px[3], &py[3], e->corner3.x, e->corner3.y, e->elevation, e->extrusion);
        if (!begin_entity (x, obj, 2))
          break;
        put_u32 (&x->b, 1);
        put_u32 (&x->b, 4);
        for (i = 0; i < 4; i++)
          {
            put_f64 (&x->b, px[i]);
            put_f64 (&x->b, py[i]);
          }
      }
      break;
    case DWG_TYPE_HATCH:
      do_hatch (x, obj);
      break;
    case DWG_TYPE_TEXT:
      {
        Dwg_Entity_TEXT *e = obj->tio.entity->tio.TEXT;
        double ix, iy, ax, ay;
        if (!e->text_value)
          break;
        ocs (&ix, &iy, e->ins_pt.x, e->ins_pt.y, e->elevation, e->extrusion);
        ocs (&ax, &ay, e->alignment_pt.x, e->alignment_pt.y, e->elevation,
             e->extrusion);
        if (!begin_entity (x, obj, 3))
          break;
        put_text_common (x, ix, iy, ax, ay, e->height, e->rotation,
                         e->width_factor, e->horiz_alignment,
                         e->vert_alignment, e->text_value);
      }
      break;
    case DWG_TYPE_ATTRIB:
      {
        Dwg_Entity_ATTRIB *e = obj->tio.entity->tio.ATTRIB;
        double ix, iy, ax, ay;
        if (!e->text_value || (e->flags & 1))
          break;
        ocs (&ix, &iy, e->ins_pt.x, e->ins_pt.y, e->elevation, e->extrusion);
        ocs (&ax, &ay, e->alignment_pt.x, e->alignment_pt.y, e->elevation,
             e->extrusion);
        if (!begin_entity (x, obj, 3))
          break;
        put_text_common (x, ix, iy, ax, ay, e->height, e->rotation,
                         e->width_factor, e->horiz_alignment,
                         e->vert_alignment, e->text_value);
      }
      break;
    case DWG_TYPE_MTEXT:
      {
        Dwg_Entity_MTEXT *e = obj->tio.entity->tio.MTEXT;
        char *u8, *plain;
        if (!e->text)
          break;
        u8 = bit_T_to_utf8 (e->text);
        if (!u8)
          break;
        plain = fdv_mtext_plain (u8);
        bit_free_T_utf8 (u8, e->text);
        if (!plain)
          break;
        if (begin_entity (x, obj, 4))
          {
            double ls = e->linespace_factor;
            put_f64 (&x->b, e->ins_pt.x);
            put_f64 (&x->b, e->ins_pt.y);
            put_f64 (&x->b, e->text_height);
            put_f64 (&x->b, e->rect_width);
            put_f64 (&x->b, atan2 (e->x_axis_dir.y, e->x_axis_dir.x));
            put_f64 (&x->b, ls > 0.2 && ls < 5 ? ls : 1.0);
            /* 세로 쓰기(위→아래) 여부를 맞춤 값의 0x80 비트로 보낸다 */
            int vert = e->flow_dir == 3;
            if (e->flow_dir == 5 && e->style && e->style->obj
                && e->style->obj->fixedtype == DWG_TYPE_STYLE)
              vert = e->style->obj->tio.object->tio.STYLE->is_vertical ? 1 : 0;
            put_u8 (&x->b, (uint8_t)((e->attachment >= 1 && e->attachment <= 9
                                          ? e->attachment
                                          : 1)
                                     | (vert ? 0x80 : 0)));
            put_str (&x->b, plain);
          }
        free (plain);
      }
      break;
    case DWG_TYPE_INSERT:
      {
        Dwg_Entity_INSERT *e = obj->tio.entity->tio.INSERT;
        put_insert (x, obj, e->block_header, e->ins_pt, e->scale, e->rotation,
                    e->extrusion, 1, 1, 0, 0);
        if (e->has_attribs)
          do_attribs (x, obj, e->num_owned, e->attribs, e->first_attrib,
                      e->last_attrib);
      }
      break;
    case DWG_TYPE_MINSERT:
      {
        Dwg_Entity_MINSERT *e = obj->tio.entity->tio.MINSERT;
        put_insert (x, obj, e->block_header, e->ins_pt, e->scale, e->rotation,
                    e->extrusion, e->num_cols, e->num_rows, e->col_spacing,
                    e->row_spacing);
        if (e->has_attribs)
          do_attribs (x, obj, e->num_owned, e->attribs, e->first_attrib,
                      e->last_attrib);
      }
      break;
    case DWG_TYPE_DIMENSION_ORDINATE:
    case DWG_TYPE_DIMENSION_LINEAR:
    case DWG_TYPE_DIMENSION_ALIGNED:
    case DWG_TYPE_DIMENSION_ANG3PT:
    case DWG_TYPE_DIMENSION_ANG2LN:
    case DWG_TYPE_DIMENSION_RADIUS:
    case DWG_TYPE_DIMENSION_DIAMETER:
    case DWG_TYPE_ARC_DIMENSION:
    case DWG_TYPE_LARGE_RADIAL_DIMENSION:
      {
        Dwg_DIMENSION_common *e
            = (Dwg_DIMENSION_common *)obj->tio.entity->tio.DIMENSION_common;
        BITCODE_3DPOINT zero = { 0, 0, 0 }, one = { 1, 1, 1 };
        BITCODE_BE up = { 0, 0, 1 };
        put_insert (x, obj, e->block, zero, one, 0, up, 1, 1, 0, 0);
      }
      break;
    case DWG_TYPE_VIEWPORT:
      {
        Dwg_Entity_VIEWPORT *e = obj->tio.entity->tio.VIEWPORT;
        BITCODE_BL i, nf = 0;
        if (!begin_entity (x, obj, 9))
          break;
        put_f64 (&x->b, e->center.x);
        put_f64 (&x->b, e->center.y);
        put_f64 (&x->b, e->width);
        put_f64 (&x->b, e->height);
        put_f64 (&x->b, e->VIEWCTR.x + e->view_target.x);
        put_f64 (&x->b, e->VIEWCTR.y + e->view_target.y);
        put_f64 (&x->b, e->VIEWSIZE);
        put_f64 (&x->b, e->VIEWTWIST);
        put_u8 (&x->b, (e->status_flag & 0x20000) ? 0 : 1);
        put_u16 (&x->b, e->id);
        if (e->frozen_layers)
          for (i = 0; i < e->num_frozen_layers; i++)
            if (e->frozen_layers[i] && e->frozen_layers[i]->obj)
              nf++;
        put_u32 (&x->b, nf);
        if (e->frozen_layers)
          for (i = 0; i < e->num_frozen_layers; i++)
            if (e->frozen_layers[i] && e->frozen_layers[i]->obj)
              put_i32 (&x->b, x->layer_of[e->frozen_layers[i]->obj->index]);
      }
      break;
    default:
      break;
    }
}

DV_EXPORT int
dv_export (const char *path, uint8_t **out, uint32_t *out_len)
{
  Dwg_Data dwg;
  Ctx x;
  int err;
  BITCODE_BL i;
  uint32_t nl = 0, nb = 0;
  size_t at;
  Dwg_Object *mspace;

  *out = NULL;
  *out_len = 0;
  memset (&dwg, 0, sizeof (dwg));
  dwg.opts = 0;
  /* DWG는 "AC10xx"로 시작한다. 그 밖(글자·이진 DXF)은 DXF로 읽는다 */
  {
    char sig[2] = { 0, 0 };
    FILE *f = fopen (path, "rb");
    if (!f)
      return -4;
    if (fread (sig, 1, 2, f) != 2)
      sig[0] = 0;
    fclose (f);
    if (sig[0] == 'A' && sig[1] == 'C')
      err = dwg_read_file (path, &dwg);
    else
      err = dxf_read_file (path, &dwg);
  }
  if (err >= DWG_ERR_CRITICAL)
    {
      dwg_free (&dwg);
      return err ? err : -1;
    }
  memset (&x, 0, sizeof (x));
  x.dwg = &dwg;
  x.layer_of = (int32_t *)malloc (sizeof (int32_t) * (dwg.num_objects + 1));
  x.block_of = (int32_t *)malloc (sizeof (int32_t) * (dwg.num_objects + 1));
  if (!x.layer_of || !x.block_of)
    {
      free (x.layer_of);
      free (x.block_of);
      dwg_free (&dwg);
      return -2;
    }
  for (i = 0; i < dwg.num_objects; i++)
    {
      Dwg_Object *o = &dwg.object[i];
      x.layer_of[i] = -1;
      x.block_of[i] = -1;
      if (o->fixedtype == DWG_TYPE_LAYER)
        x.layer_of[i] = (int32_t)nl++;
      else if (o->fixedtype == DWG_TYPE_BLOCK_HEADER)
        x.block_of[i] = (int32_t)nb++;
    }
  mspace = dwg_model_space_object (&dwg);

  put (&x.b, "DWV1", 4);
  put_u32 (&x.b, nl);
  for (i = 0; i < dwg.num_objects; i++)
    {
      Dwg_Object *o = &dwg.object[i];
      Dwg_Object_LAYER *l;
      if (o->fixedtype != DWG_TYPE_LAYER)
        continue;
      l = o->tio.object->tio.LAYER;
      put_T (&x.b, l->name);
      {
        uint32_t c = color_code (&l->color);
        put_u32 (&x.b, c <= 1 ? 2 : c);
      }
      put_u8 (&x.b, (uint8_t)((l->off || l->color.index < 0 ? 1 : 0)
                              | (l->frozen ? 2 : 0)));
    }
  put_u32 (&x.b, nb);
  for (i = 0; i < dwg.num_objects; i++)
    {
      Dwg_Object *o = &dwg.object[i];
      Dwg_Object_BLOCK_HEADER *bh;
      Dwg_Object *e;
      int guard = 0;
      if (o->fixedtype != DWG_TYPE_BLOCK_HEADER)
        continue;
      bh = o->tio.object->tio.BLOCK_HEADER;
      put_T (&x.b, bh->name);
      put_u8 (&x.b, (uint8_t)((bh->blkisxref ? 1 : 0) | (o == mspace ? 2 : 0)));
      put_T (&x.b, bh->blkisxref ? bh->xref_pname : NULL);
      put_f64 (&x.b, bh->base_pt.x);
      put_f64 (&x.b, bh->base_pt.y);
      at = x.b.n;
      put_u32 (&x.b, 0);
      x.count = 0;
      for (e = get_first_owned_entity (o); e && guard < 50000000;
           e = get_next_owned_entity (o, e), guard++)
        do_entity (&x, e);
      patch_u32 (&x.b, at, x.count);
    }
  {
    uint32_t nlay = 0;
    at = x.b.n;
    put_u32 (&x.b, 0);
    for (i = 0; i < dwg.num_objects; i++)
      {
        Dwg_Object *o = &dwg.object[i];
        Dwg_Object_LAYOUT *l;
        Dwg_Object_PLOTSETTINGS *ps;
        if (o->fixedtype != DWG_TYPE_LAYOUT)
          continue;
        l = o->tio.object->tio.LAYOUT;
        ps = &l->plotsettings;
        put_T (&x.b, l->layout_name);
        put_u16 (&x.b, l->tab_order);
        put_i32 (&x.b, l->block_header && l->block_header->obj
                           ? x.block_of[l->block_header->obj->index]
                           : -1);
        put_f64 (&x.b, l->LIMMIN.x);
        put_f64 (&x.b, l->LIMMIN.y);
        put_f64 (&x.b, l->LIMMAX.x);
        put_f64 (&x.b, l->LIMMAX.y);
        put_f64 (&x.b, l->EXTMIN.x);
        put_f64 (&x.b, l->EXTMIN.y);
        put_f64 (&x.b, l->EXTMAX.x);
        put_f64 (&x.b, l->EXTMAX.y);
        put_f64 (&x.b, ps->paper_width);
        put_f64 (&x.b, ps->paper_height);
        nlay++;
      }
    patch_u32 (&x.b, at, nlay);
  }
  free (x.layer_of);
  free (x.block_of);
  dwg_free (&dwg);
  if (x.b.oom)
    {
      free (x.b.p);
      return -3;
    }
  *out = x.b.p;
  *out_len = (uint32_t)x.b.n;
  return 0;
}

DV_EXPORT void
dv_free (uint8_t *p)
{
  free (p);
}
