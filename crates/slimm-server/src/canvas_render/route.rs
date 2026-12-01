// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Where an edge runs, the same geometry as the app's `canvas_edge_route.dart`.

use super::scene::{Bx, End, Side};

pub type Pt = (f64, f64);

/// How far an arrowhead reaches back from its tip, and half the width of its base.
const ARROW_LENGTH: f64 = 14.0;
const ARROW_HALF_WIDTH: f64 = 6.0;

/// A cubic between two anchors.
#[derive(Debug, Clone, Copy)]
pub struct Route {
    pub start: Pt,
    pub c1: Pt,
    pub c2: Pt,
    pub end: Pt,
}

impl Route {
    pub fn at(&self, t: f64) -> Pt {
        let u = 1.0 - t;
        let w = [u * u * u, 3.0 * u * u * t, 3.0 * u * t * t, t * t * t];
        let pts = [self.start, self.c1, self.c2, self.end];
        (
            pts.iter().zip(w).map(|(p, w)| p.0 * w).sum(),
            pts.iter().zip(w).map(|(p, w)| p.1 * w).sum(),
        )
    }

    /// The box around the route's four points, which the curve never leaves.
    pub fn bounds(&self) -> Bx {
        let pts = [self.start, self.c1, self.c2, self.end];
        let min = |f: fn(&Pt) -> f64| pts.iter().map(f).fold(f64::INFINITY, f64::min);
        let max = |f: fn(&Pt) -> f64| pts.iter().map(f).fold(f64::NEG_INFINITY, f64::max);
        let (x0, y0, x1, y1) = (min(|p| p.0), min(|p| p.1), max(|p| p.0), max(|p| p.1));
        Bx {
            x: x0,
            y: y0,
            w: x1 - x0,
            h: y1 - y0,
        }
    }

    /// The head at the end, as three corners.
    pub fn end_head(&self) -> [Pt; 3] {
        head(self.end, sub(self.end, towards(self.c2, self.end, self.c1)))
    }

    /// The head at the start, as three corners.
    pub fn start_head(&self) -> [Pt; 3] {
        head(
            self.start,
            sub(self.start, towards(self.c1, self.start, self.c2)),
        )
    }
}

fn sub(a: Pt, b: Pt) -> Pt {
    (a.0 - b.0, a.1 - b.1)
}

fn dist(a: Pt) -> f64 {
    a.0.hypot(a.1)
}

fn towards(control: Pt, tip: Pt, fallback: Pt) -> Pt {
    if dist(sub(control, tip)) > 1e-6 {
        control
    } else {
        fallback
    }
}

fn head(tip: Pt, heading: Pt) -> [Pt; 3] {
    let length = dist(heading);
    let dir = if length == 0.0 {
        (1.0, 0.0)
    } else {
        (heading.0 / length, heading.1 / length)
    };
    let back = (tip.0 - dir.0 * ARROW_LENGTH, tip.1 - dir.1 * ARROW_LENGTH);
    let normal = (-dir.1 * ARROW_HALF_WIDTH, dir.0 * ARROW_HALF_WIDTH);
    [
        tip,
        (back.0 + normal.0, back.1 + normal.1),
        (back.0 - normal.0, back.1 - normal.1),
    ]
}

fn side_normal(side: Side) -> Pt {
    match side {
        Side::Top => (0.0, -1.0),
        Side::Bottom => (0.0, 1.0),
        Side::Left => (-1.0, 0.0),
        Side::Right => (1.0, 0.0),
        Side::Auto => (0.0, 0.0),
    }
}

fn side_anchor(b: Bx, side: Side) -> Pt {
    match side {
        Side::Top => (b.x + b.w / 2.0, b.y),
        Side::Bottom => (b.x + b.w / 2.0, b.y + b.h),
        Side::Left => (b.x, b.y + b.h / 2.0),
        Side::Right => (b.x + b.w, b.y + b.h / 2.0),
        Side::Auto => b.centre(),
    }
}

fn facing_side(b: Bx, toward: Pt) -> Side {
    let c = b.centre();
    let (dx, dy) = (toward.0 - c.0, toward.1 - c.1);
    if dx.abs() >= dy.abs() {
        if dx >= 0.0 { Side::Right } else { Side::Left }
    } else if dy >= 0.0 {
        Side::Bottom
    } else {
        Side::Top
    }
}

struct Resolved {
    point: Pt,
    side: Option<Side>,
}

fn resolve(end: &End, bx: Option<Bx>, toward: Pt) -> Option<Resolved> {
    match end {
        End::Free(x, y) => Some(Resolved {
            point: (*x, *y),
            side: None,
        }),
        End::Attached(_, side) => {
            let b = bx?;
            let side = if *side == Side::Auto {
                facing_side(b, toward)
            } else {
                *side
            };
            Some(Resolved {
                point: side_anchor(b, side),
                side: Some(side),
            })
        }
    }
}

fn centre_of(end: &End, bx: Option<Bx>) -> Option<Pt> {
    match end {
        End::Free(x, y) => Some((*x, *y)),
        End::Attached(..) => bx.map(Bx::centre),
    }
}

fn normal_of(end: &Resolved, other: Pt) -> Pt {
    if let Some(side) = end.side {
        return side_normal(side);
    }
    let away = sub(other, end.point);
    let d = dist(away);
    if d == 0.0 {
        (0.0, 0.0)
    } else {
        (away.0 / d, away.1 / d)
    }
}

/// The route over the boxes its ends sit at, or `None` while an attached end has no box.
pub fn route(from: &End, to: &End, from_box: Option<Bx>, to_box: Option<Bx>) -> Option<Route> {
    let from_centre = centre_of(from, from_box)?;
    let to_centre = centre_of(to, to_box)?;
    let a = resolve(from, from_box, to_centre)?;
    let b = resolve(to, to_box, from_centre)?;
    let reach = dist(sub(b.point, a.point));
    let pull = (reach / 2.0).clamp(40.0, 200.0).min(reach * 2.0);
    let (na, nb) = (normal_of(&a, b.point), normal_of(&b, a.point));
    let straight = reach < 1e-6;
    Some(Route {
        start: a.point,
        c1: if straight {
            a.point
        } else {
            (a.point.0 + na.0 * pull, a.point.1 + na.1 * pull)
        },
        c2: if straight {
            b.point
        } else {
            (b.point.0 + nb.0 * pull, b.point.1 + nb.1 * pull)
        },
        end: b.point,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::ids::CanvasObjectId;

    fn id() -> CanvasObjectId {
        CanvasObjectId(uuid::Uuid::nil())
    }

    #[test]
    fn auto_ends_leave_from_the_facing_sides() {
        let left = Bx {
            x: 0.0,
            y: 0.0,
            w: 100.0,
            h: 50.0,
        };
        let right = Bx {
            x: 300.0,
            y: 0.0,
            w: 100.0,
            h: 50.0,
        };
        let r = route(
            &End::Attached(id(), Side::Auto),
            &End::Attached(id(), Side::Auto),
            Some(left),
            Some(right),
        )
        .unwrap();
        assert_eq!(r.start, (100.0, 25.0));
        assert_eq!(r.end, (300.0, 25.0));
        assert!(r.c1.0 > r.start.0 && r.c2.0 < r.end.0);
    }

    #[test]
    fn an_attached_end_without_a_box_has_no_route() {
        let free = End::Free(0.0, 0.0);
        assert!(route(&End::Attached(id(), Side::Auto), &free, None, None).is_none());
    }
}
