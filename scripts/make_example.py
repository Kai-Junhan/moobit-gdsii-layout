"""Create a small, fully specified layout model without external dependencies."""
from pathlib import Path
import json
root=Path(__file__).resolve().parents[1]
def point(x,y):return dict(x=x,y=y)
def polygon(layer,points,datatype=0):
 return dict(layer=layer,datatype=datatype,points=[point(*p) for p in points],kind='boundary',properties=[])
def reference(cell,x,y,**kw):
 value=dict(cell=cell,origin=point(x,y),columns=1,rows=1,column_span=point(0,0),row_span=point(0,0),is_array=False,reflection=False,magnification=1.0,angle=0.0,absolute_magnification=False,absolute_angle=False,properties=[])
 value.update(kw);return value
def cell(name):return dict(name=name,polygons=[],paths=[],labels=[],references=[])
unit=cell('UNIT')
unit['polygons']=[polygon(1,[(0,0),(800,0),(800,400),(0,400),(0,0)]),polygon(2,[(300,-100),(500,-100),(500,500),(300,500),(300,-100)])]
unit['paths']=[dict(layer=3,datatype=0,points=[point(100,200),point(700,200)],width=80,path_type=2,begin_extension=0,end_extension=0,properties=[dict(attribute=1,value='metal-route')])]
unit['labels']=[dict(layer=10,texttype=0,text='UNIT',origin=point(0,600),presentation=5,reflection=False,magnification=1.0,angle=0.0,absolute_magnification=False,absolute_angle=False,properties=[])]
tile=cell('TILE')
tile['references']=[reference('UNIT',0,0,is_array=True,columns=4,rows=3,column_span=point(4800,0),row_span=point(0,3000))]
top=cell('TOP')
top['references']=[reference('TILE',0,0),reference('TILE',6000,0,angle=90.0,reflection=True)]
model=dict(name='CHIP_DEMO',version=600,user_unit=0.001,precision=1e-9,cells=[unit,tile,top])
(root/'examples/chip.json').write_text(json.dumps(model,indent=2)+'\n',encoding='utf-8')
print('examples/chip.json: 24 UNIT instances, 48 polygons, 24 paths, 24 labels')
